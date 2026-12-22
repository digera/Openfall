package main

// Client-only combat audio. Snapshot-derived one-shots plus retriggered
// Wirebang grains for charge wind-ups and the thunderbolt beam.
//
// Anything that happens in the world is played at the place it happens, heard
// from the camera's eye and facing. Anything that happens to the local player
// - their own cast, their own pain, the hit they just landed - is played flat
// on the listener, because it has no position they could hear it from.

import "core:fmt"
import ma "vendor:miniaudio"
import sfx "game:sfx"

Audio_Loop :: enum u8 {
	Off,
	Missile_Charge,
	Orb_Charge,
	Lance_Charge,
	Blink_Charge,
	Lightning_Charge,
	Thunder_Beam,
}

// A wind-up or beam heard on someone else, one slot per entity. The local
// player's own loop is a single global state because there can only be one of
// it; other people's are not, and collapsing them would put two wisps charging
// at opposite ends of the plaza in the middle of the listener's head.
Remote_Loop :: struct {
	kind:  Audio_Loop,
	timer: f32,
	// Last spell seen in this caster's hand, so a transfer gulp plays once
	// when the channel appears and not again while it is held.
	heard: Spell_ID,
	// Newest snapshot already checked for a rune throw, so each one is judged
	// once however many frames it stays newest.
	launch_checked_tick: u32,
}

Client_Audio :: struct {
	eng: ma.engine,
	ok:  bool,

	warmed:          bool,
	session_entity:  Entity_ID,
	loop:            Audio_Loop,
	loop_timer:      f32,
	loop_charge:     f32,
	remote_loops:    [MAX_ENTITIES]Remote_Loop,
	thunder_hit_timer: f32,

	// Rocks: a grain timer per body for its vacuum and per team for its
	// crusher, and what each pack held last, to hear one leave it.
	vacuum_timer:    [MAX_ENTITIES]f32,
	crusher_timer:   [TEAM_COUNT]f32,
	prev_haul:       [MAX_ENTITIES]f32,
	prev_haul_pulse: f32,
	prev_shot_pulse: f32,

	prev_hit_marker: f32,
	prev_on_ground:  bool,
	prev_vel_z:      f32,
	prev_dead:       [MAX_ENTITIES]bool,
	prev_proj_ids:   [MAX_SNAPSHOT_PROJECTILES]u32,
	prev_proj_count: int,

	confirm_id:     Entity_ID,
	confirm_until:  f64,
}

client_audio: Client_Audio

client_audio_init :: proc() {
	if ma.engine_init(nil, &client_audio.eng) != .SUCCESS {
		fmt.eprintln("[Audio] miniaudio engine init failed")
		client_audio.ok = false
		return
	}
	if !sfx.init(&client_audio.eng) {
		fmt.eprintln("[Audio] failed to cache SFX scripts")
		ma.engine_uninit(&client_audio.eng)
		client_audio.ok = false
		return
	}
	client_audio.ok = true
	client_audio.prev_on_ground = true
	fmt.println("[Audio] SFX scripts cached")
}

client_audio_shutdown :: proc() {
	if client_audio.ok {
		sfx.uninit()
		ma.engine_uninit(&client_audio.eng)
	}
	client_audio = {}
}

client_audio_reset :: proc() {
	client_audio.warmed = false
	client_audio.loop = .Off
	client_audio.loop_timer = 0
	client_audio.remote_loops = {}
	client_audio.thunder_hit_timer = 0
	client_audio.confirm_id = INVALID_ENTITY
	client_audio.session_entity = INVALID_ENTITY
}

client_audio_play :: proc(cue: sfx.Cue) {
	if !client_audio.ok {
		return
	}
	sfx.play_cue(&client_audio.eng, cue)
}

// Roughly where a wisp holds its cast orb: high enough on the body that a
// sound from it is not coming out of someone's shins.
AUDIO_HAND_M :: f32(CHARACTER_HEIGHT_M * 0.62)

// How far a sound carries. Every placed cue picks one: the same explosion has
// to be audible across a lane and the same charge grain has to stay the
// caster's business, and neither works with one falloff for both.
Audio_Carry :: enum u8 {
	Near, // spellwork in someone's hands
	Mid,  // casts, small impacts, a body being hit
	Far,  // orbs, sky bolts, thunder
}

@(private = "file")
CARRY_FALLOFF := [Audio_Carry]sfx.Emitter {
	.Near = {min_dist = 2.5, max_dist = 40,  rolloff = 1.3,  volume = 1},
	.Mid  = {min_dist = 5,   max_dist = 80,  rolloff = 1.0,  volume = 1},
	.Far  = {min_dist = 12,  max_dist = 170, rolloff = 0.85, volume = 1},
}

// Play `cue` at `pos` in world space.
client_audio_play_at :: proc(cue: sfx.Cue, carry: Audio_Carry, pos: vec3, volume: f32 = 1) {
	if !client_audio.ok {
		return
	}
	em := CARRY_FALLOFF[carry]
	em.pos = {pos.x, pos.y, pos.z}
	em.volume *= volume
	sfx.play_cue_at(&client_audio.eng, cue, em)
}

// The ear, moved to the camera every frame before anything is played from it.
// It takes the eye position and the look angles but none of the view kick:
// bob, land dip and cast recoil are there to be felt, and a pan that shivered
// with them would only be noise.
@(private = "file")
client_audio_update_listener :: proc(gc: ^Game_Client) {
	pred := &gc.client_world.prediction
	eye := client_prediction_render_pos(pred, gc.render_alpha) + vec3{0, 0, character_eye_height(pred.predicted_char)}
	fwd := camera_forward(gc.view_yaw, gc.view_pitch)
	sfx.set_listener(&client_audio.eng, {eye.x, eye.y, eye.z}, {fwd.x, fwd.y, fwd.z}, {0, 0, 1})
}

client_sfx_note_fizzle :: proc(gc: ^Game_Client) {
	if gc.charging_spell == .None {
		return
	}
	if SPELL_DEFS[gc.charging_spell].payload == .Beam {
		return
	}
	if gc.charge_accum > 0.04 {
		client_audio_play(.Fizzle)
	}
}

// A transfer is one gulp at the moment it fires. The bars keep moving after
// that with no sound of their own.
@(private = "file")
transfer_cue :: proc(spell: Spell_ID) -> (sfx.Cue, bool) {
	#partial switch spell {
	case .Stamina_To_Mana:
		return .Transfer_Mana, true
	case .Health_To_Stamina:
		return .Transfer_Stamina, true
	case .Friendly_Heal:
		return .Transfer_Heal, true
	}
	return .Fizzle, false
}

@(private = "file")
cast_cue :: proc(spell: Spell_ID) -> (sfx.Cue, bool) {
	if cue, ok := transfer_cue(spell); ok {
		return cue, true
	}
	#partial switch spell {
	case .Arcane_Missile:
		return .Missile_Cast, true
	case .Arcane_Orb:
		return .Orb_Cast, true
	case .Frost_Lance:
		return .Lance_Cast, true
	case .Call_Lightning:
		return .Lightning_Cast, true
	case .Blink:
		// Arrival is the sound; the wind-up is the charge grain.
	}
	return .Fizzle, false
}

// The local player's own cast. Flat on the listener: it left their hands.
client_sfx_play_cast :: proc(spell: Spell_ID) {
	if cue, ok := cast_cue(spell); ok {
		client_audio_play(cue)
	}
}

// Someone else's, played where what they threw entered the world.
client_sfx_play_cast_at :: proc(spell: Spell_ID, pos: vec3) {
	if cue, ok := cast_cue(spell); ok {
		client_audio_play_at(cue, spell == .Arcane_Orb ? .Far : .Mid, pos)
	}
}

@(private = "file")
spell_audio_loop :: proc(spell: Spell_ID) -> Audio_Loop {
	#partial switch spell {
	case .Arcane_Missile:
		return .Missile_Charge
	case .Arcane_Orb:
		return .Orb_Charge
	case .Frost_Lance:
		return .Lance_Charge
	case .Blink:
		return .Blink_Charge
	case .Call_Lightning:
		return .Lightning_Charge
	case .Thunderbolt:
		return .Thunder_Beam
	}
	return .Off
}

@(private = "file")
loop_cue :: proc(kind: Audio_Loop) -> (sfx.Cue, bool) {
	switch kind {
	case .Off:
		return .Fizzle, false
	case .Missile_Charge:
		return .Missile_Charge, true
	case .Orb_Charge:
		return .Orb_Charge, true
	case .Lance_Charge:
		return .Lance_Charge, true
	case .Blink_Charge:
		return .Blink_Charge, true
	case .Lightning_Charge:
		return .Lightning_Charge, true
	case .Thunder_Beam:
		return .Thunder_Loop, true
	}
	return .Fizzle, false
}

@(private = "file")
loop_interval :: proc(kind: Audio_Loop, charge: f32) -> f32 {
	t := clampf(charge, 0, 1)
	switch kind {
	case .Off:
		return 1
	case .Missile_Charge:
		return lerpf(0.14, 0.07, t)
	case .Orb_Charge:
		return lerpf(0.18, 0.10, t)
	case .Lance_Charge:
		return lerpf(0.13, 0.07, t)
	case .Blink_Charge:
		return lerpf(0.12, 0.06, t)
	case .Lightning_Charge:
		return lerpf(0.20, 0.09, t)
	case .Thunder_Beam:
		return 0.075
	}
	return 0.12
}

@(private = "file")
impact_cue :: proc(spell: Spell_ID) -> (sfx.Cue, bool) {
	#partial switch spell {
	case .Arcane_Missile:
		return .Missile_Impact, true
	case .Arcane_Orb:
		return .Orb_Impact, true
	case .Frost_Lance:
		return .Lance_Impact, true
	}
	return .Fizzle, false
}

client_audio_update :: proc(gc: ^Game_Client, dt: f32) {
	if !client_audio.ok {
		return
	}
	if gc.phase != .Playing {
		client_audio_reset()
		return
	}

	world := &gc.client_world
	if client_audio.session_entity != world.local_entity_id {
		client_audio.session_entity = world.local_entity_id
		client_audio.warmed = false
	}

	client_audio_update_listener(gc)

	if !client_audio.warmed {
		client_audio_capture(gc)
		client_audio.warmed = true
		client_audio_update_loop(gc, dt)
		return
	}

	client_audio_update_loop(gc, dt)
	client_audio_update_remote_loops(gc, dt)
	client_audio_remote_launches(gc)
	client_audio_world_events(gc, dt)
	client_audio_rocks(gc, dt)
	client_audio_local_events(gc)
	client_audio_capture_projectiles(world)
}

@(private = "file")
client_audio_desired_loop :: proc(gc: ^Game_Client) -> (kind: Audio_Loop, charge: f32) {
	if gc.charging_spell != .None {
		def := &SPELL_DEFS[gc.charging_spell]
		return spell_audio_loop(gc.charging_spell), spell_charge_frac(def, gc.charge_accum)
	}
	// A beam the server has lit but the local charge has already dropped: the
	// sound follows the server, since that is what is doing the damage.
	if beam, lit := client_world_local_beam(&gc.client_world); lit && beam.spell_id == .Thunderbolt {
		return .Thunder_Beam, 1
	}
	return .Off, 0
}

@(private = "file")
client_audio_update_loop :: proc(gc: ^Game_Client, dt: f32) {
	kind, charge := client_audio_desired_loop(gc)
	if kind != client_audio.loop {
		client_audio.loop = kind
		client_audio.loop_timer = 0
	}
	client_audio.loop_charge = charge
	if kind == .Off {
		return
	}
	client_audio.loop_timer -= dt
	if client_audio.loop_timer <= 0 {
		if cue, ok := loop_cue(kind); ok {
			client_audio_play(cue)
		}
		client_audio.loop_timer = loop_interval(kind, charge)
	}
}

// Rise that only a rune puts on a body. A rune sets the rise to
// max(rise, GUST_LIFT_SPEED), and snapshots are two ticks apart, so a body
// seen within two ticks of the throw is rising at most that and at least two
// ticks of gravity less. A jump leaves at 6.6 m/s and cannot get here; a blast
// that could usually overshoots it.
@(private = "file")
RUNE_RISE_MIN :: GUST_LIFT_SPEED - 2 * CHARACTER_GRAVITY * SIMULATION_DT - 0.05
@(private = "file")
RUNE_RISE_MAX :: GUST_LIFT_SPEED + 0.05

// Near enough a rune to have been thrown by it within the last snapshot: two
// ticks at the speed cap is a metre of travel, and two ticks of rise half that.
@(private = "file")
rune_nearby :: proc(pad_pos, feet: vec3) -> bool {
	reach := GUST_PAD_RADIUS_M + 2 * CHARACTER_MAX_SPEED * SIMULATION_DT
	dx := feet.x - pad_pos.x
	dy := feet.y - pad_pos.y
	dz := feet.z - pad_pos.z
	return dx * dx + dy * dy <= reach * reach && dz >= -0.2 && dz <= GUST_PAD_REACH_Z + 0.5
}

// Someone else thrown off a rune. There is no event for it on the wire, and the
// owner's launch is predicted locally, so this is read from what every snapshot
// already carries: a body whose rise has just entered the band only a rune
// produces, next to a rune this client knows about. Runes out of the snapshot's
// nearest four go unheard, which is also about where Mid carry gives out.
@(private = "file")
client_audio_remote_launches :: proc(gc: ^Game_Client) {
	world := &gc.client_world
	pred := &world.prediction
	for i in 0 ..< MAX_ENTITIES {
		slot := &client_audio.remote_loops[i]
		remote := &world.remote_entities[i]
		if !remote.active || remote.count < 2 || Entity_ID(i) == world.local_entity_id {
			continue
		}
		if remote.ticks[0] == slot.launch_checked_tick {
			continue
		}
		slot.launch_checked_tick = remote.ticks[0]
		newer := remote.states[0]
		older := remote.states[1]
		if newer.dead || newer.vel.z < RUNE_RISE_MIN || newer.vel.z > RUNE_RISE_MAX ||
		   older.vel.z >= RUNE_RISE_MIN {
			continue
		}
		for k in 0 ..< pred.pad_count {
			pad := &pred.pads[k]
			if rune_nearby(pad.pos, newer.pos) {
				client_audio_play_at(.Gust_Launch, .Mid, newer.pos)
				break
			}
		}
	}
}

// Everyone else's spellwork, one grain stream per caster from the orb in their
// hand. Every grain is a fresh one-shot placed where its caster is now, so a
// wind-up follows a wisp that is strafing while it charges without any voice
// having to be tracked and moved. What they are winding is in every snapshot
// for the cast orb's sake, which is the same thing the sound is: a telegraph
// that only counts as counterplay if it can be read from across the plaza.
@(private = "file")
client_audio_update_remote_loops :: proc(gc: ^Game_Client, dt: f32) {
	world := &gc.client_world
	for i in 0 ..< MAX_ENTITIES {
		slot := &client_audio.remote_loops[i]
		remote := &world.remote_entities[i]

		kind := Audio_Loop.Off
		if remote.active && !remote.display_state.dead && Entity_ID(i) != world.local_entity_id {
			kind = spell_audio_loop(remote.channel_spell)
			if remote.channel_spell != slot.heard {
				slot.heard = remote.channel_spell
				if cue, ok := transfer_cue(remote.channel_spell); ok {
					pos := remote.display_state.pos + vec3{0, 0, AUDIO_HAND_M}
					client_audio_play_at(cue, .Near, pos)
				}
			}
		} else {
			slot.heard = .None
		}
		if kind != slot.kind {
			slot.kind = kind
			slot.timer = 0
		}
		if kind == .Off {
			continue
		}
		slot.timer -= dt
		if slot.timer > 0 {
			continue
		}
		slot.timer = loop_interval(kind, remote.channel_frac)
		cue, ok := loop_cue(kind)
		if !ok {
			continue
		}
		// A beam is heard from the caster, since that is where it pours out of,
		// and carries further than a wind-up does.
		pos := remote.display_state.pos + vec3{0, 0, AUDIO_HAND_M}
		client_audio_play_at(cue, kind == .Thunder_Beam ? .Far : .Near, pos)
	}
}

@(private = "file")
VACUUM_GRAIN_SEC :: f32(0.13)
@(private = "file")
CRUNCH_GRAIN_SEC :: f32(0.15)

// Vacuums, packs filling and emptying, and the crushers.
@(private = "file")
client_audio_rocks :: proc(gc: ^Game_Client, dt: f32) {
	world := &gc.client_world
	a := &client_audio
	for i in 1 ..< MAX_ENTITIES {
		local := Entity_ID(i) == world.local_entity_id
		on := false
		pos: vec3
		if local {
			on = vacuum_running(gc.move_input, gc.charging_spell, world.prediction.predicted_char.dead)
		} else {
			remote := &world.remote_entities[i]
			if !remote.active || remote.count == 0 || remote.display_state.dead {
				a.prev_haul[i] = 0
				a.vacuum_timer[i] = 0
				continue
			}
			on = remote.vacuuming
			pos = remote.display_state.pos + vec3{0, 0, AUDIO_HAND_M}
			haul := carry_total(remote.carrying_ore)
			if haul < a.prev_haul[i] - 1 {
				client_audio_play_at(.Rock_Shot, .Mid, pos)
			}
			a.prev_haul[i] = haul
		}
		if !on {
			a.vacuum_timer[i] = 0
			continue
		}
		a.vacuum_timer[i] -= dt
		if a.vacuum_timer[i] <= 0 {
			a.vacuum_timer[i] = VACUUM_GRAIN_SEC
			if local {
				client_audio_play(.Vacuum_Loop)
			} else {
				client_audio_play_at(.Vacuum_Loop, .Near, pos)
			}
		}
	}

	if world.haul_pulse > a.prev_haul_pulse {
		client_audio_play(.Rock_Gulp)
	}
	if world.shot_pulse > a.prev_shot_pulse {
		client_audio_play(.Rock_Shot)
	}
	a.prev_haul_pulse = world.haul_pulse
	a.prev_shot_pulse = world.shot_pulse

	for team in TEAMS {
		ti := team_index(team)
		// Turning is not enough: the rolls run on a little after the last bite.
		if !world.have_game_state || world.game_state.crusher_spin[ti] < 100 {
			a.crusher_timer[ti] = 0
			continue
		}
		a.crusher_timer[ti] -= dt
		if a.crusher_timer[ti] <= 0 {
			a.crusher_timer[ti] = CRUNCH_GRAIN_SEC
			client_audio_play_at(.Rock_Crunch, .Far, crusher_position(team) + vec3{0, 0, CRUSHER_ROLL_Z})
		}
	}
}

@(private = "file")
client_audio_world_events :: proc(gc: ^Game_Client, dt: f32) {
	world := &gc.client_world
	now := world.local_time

	for i in 0 ..< MAX_CLIENT_IMPACTS {
		im := &world.impacts[i]
		if !im.live || im.age < 0.999 {
			continue
		}
		if cue, ok := impact_cue(im.spell); ok {
			client_audio_play_at(cue, im.spell == .Arcane_Orb ? .Far : .Mid, im.pos)
		}
	}

	for i in 0 ..< MAX_CLIENT_STRIKES {
		s := &world.strikes[i]
		if !s.live || s.life < 0.999 {
			continue
		}
		client_audio_play_at(.Lightning_Strike, .Far, s.pos)
	}

	for i in 0 ..< world.projectile_count {
		cp := &world.projectiles[i]
		if !cp.present {
			continue
		}
		if client_audio_saw_projectile(cp.snap.id) {
			continue
		}
		if cp.snap.owner_id == world.local_entity_id {
			continue
		}
		client_sfx_play_cast_at(cp.snap.spell_id, cp.snap.pos)
	}

	if world.hit_marker > 0.05 && client_audio.prev_hit_marker <= 0.05 {
		client_audio_play(.Hit_Confirm)
	}
	if world.hit_marker > 0.4 && world.target_id != INVALID_ENTITY {
		client_audio.confirm_id = world.target_id
		client_audio.confirm_until = now + 1.6
	}
	client_audio.prev_hit_marker = world.hit_marker

	if beam, lit := client_world_local_beam(world); lit && beam.spell_id == .Thunderbolt && beam.hit {
		if world.target_id != INVALID_ENTITY {
			client_audio.confirm_id = world.target_id
			client_audio.confirm_until = now + 0.4
		}
		client_audio.thunder_hit_timer -= dt
		if client_audio.thunder_hit_timer <= 0 {
			// At the far end of the beam, where the body it is cooking is.
			client_audio_play_at(.Thunder_Hit, .Far, beam.end)
			client_audio.thunder_hit_timer = 0.12
		}
	} else {
		client_audio.thunder_hit_timer = 0
	}

	for i in 0 ..< MAX_ENTITIES {
		remote := &world.remote_entities[i]
		dead_now := remote.active && remote.count > 0 && remote.states[0].dead
		if !client_audio.prev_dead[i] && dead_now {
			if Entity_ID(i) == client_audio.confirm_id && now <= client_audio.confirm_until {
				client_audio_play(.Kill)
			}
		}
		client_audio.prev_dead[i] = dead_now
	}
}

@(private = "file")
client_audio_local_events :: proc(gc: ^Game_Client) {
	pred := &gc.client_world.prediction
	char := pred.predicted_char

	if pred.died {
		client_audio_play(.Death)
		pred.died = false
	} else if pred.damage_taken > 0 {
		client_audio_play(.Hurt)
	}

	if pred.teleported {
		client_audio_play(.Blink_Arrive)
	}
	if pred.launched {
		client_audio_play(.Gust_Launch)
	}
	if pred.respawned {
		client_audio_play(.Respawn)
	}

	if pred.initialized && !char.dead {
		if client_audio.prev_on_ground && !char.on_ground && char.vel.z > 2.0 {
			client_audio_play(.Jump)
		}
		if !client_audio.prev_on_ground && char.on_ground && client_audio.prev_vel_z < -2.5 {
			client_audio_play(.Land)
		}
	}
	client_audio.prev_on_ground = char.on_ground
	client_audio.prev_vel_z = char.vel.z
}

@(private = "file")
client_audio_capture :: proc(gc: ^Game_Client) {
	world := &gc.client_world
	pred := &world.prediction
	client_audio.prev_on_ground = pred.predicted_char.on_ground
	client_audio.prev_vel_z = pred.predicted_char.vel.z
	client_audio.prev_hit_marker = world.hit_marker
	client_audio_capture_projectiles(world)
	for i in 0 ..< MAX_ENTITIES {
		remote := &world.remote_entities[i]
		client_audio.prev_dead[i] = remote.active && remote.count > 0 && remote.states[0].dead
	}
}

@(private = "file")
client_audio_capture_projectiles :: proc(world: ^Client_World) {
	client_audio.prev_proj_count = 0
	for i in 0 ..< world.projectile_count {
		if !world.projectiles[i].present {
			continue
		}
		if client_audio.prev_proj_count >= MAX_SNAPSHOT_PROJECTILES {
			break
		}
		client_audio.prev_proj_ids[client_audio.prev_proj_count] = world.projectiles[i].snap.id
		client_audio.prev_proj_count += 1
	}
}

@(private = "file")
client_audio_saw_projectile :: proc(id: u32) -> bool {
	for i in 0 ..< client_audio.prev_proj_count {
		if client_audio.prev_proj_ids[i] == id {
			return true
		}
	}
	return false
}
