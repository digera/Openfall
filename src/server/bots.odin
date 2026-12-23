package main

import "core:fmt"
import "core:math"
import "core:math/rand"

// Server-side bots. Each team spawns BOTS_PER_TEAM bots (default 1),
// independent of how many humans have joined. Override at runtime with the
// BOTS_PER_TEAM environment variable.
//
// Behaviour: pick an enemy ore pylon, walk there through the lane graph with
// local obstacle steering, mine it, and fight anything hostile with
// line-of-sight on the way. It vacuums up what it knocks loose, and once it has
// a load worth carrying it walks home and shoots it into the crusher.

BOTS_PER_TEAM :: 1
MAX_BOTS      :: TEAM_COUNT * TEAM_SIZE

Bot_Mode :: enum u8 {
	Travel,
	Mine,
	Dump,
}

Bot :: struct {
	active: bool,
	id:     Entity_ID,
	team:   Team_ID,

	mode:            Bot_Mode,
	objective:       int,      // pylon index
	objective_timer: f32,

	// Working a tower. Set when the bot is in range of its objective with no
	// player to fight, and it drives the aim and the beam the same way a
	// player target does.
	mining:          bool,
	mine_point:      vec3,

	// Going after loose rock. `rock` is a chunk slot, -1 for none. A bot that
	// has been at it a while with nothing to show gives up for a bit: the rock
	// is somewhere it cannot get to.
	rock:            int,
	rock_haul:       f32,
	rock_timer:      f32,
	rock_ignore:     f32,

	target:          Entity_ID,
	target_timer:    f32,
	target_pos:      vec3,     // last known
	target_vel:      vec3,

	aim_yaw:         f32,
	aim_pitch:       f32,
	aim_err_yaw:     f32,
	aim_err_pitch:   f32,
	aim_err_timer:   f32,

	strafe_dir:      f32,
	strafe_timer:    f32,
	steer:           f32,      // -1 / 0 / +1 lateral avoidance
	steer_timer:     f32,
	orbit_phase:     f32,
	stuck_pos:       vec3,
	stuck_timer:     f32,

	cast_timer:      f32,
	next_spell:      Spell_ID, // chosen ahead of the shot so the aim can lead it
	charge_spell:    Spell_ID, // spell currently being wound up, .None when idle
	charge_time:     f32,
	beam_hold:       f32,      // how long this burst of a beam is kept on the target
	jump_timer:      f32,
	think_offset:    int,
}

BOT_DEBUG_STUCK   :: #config(NEXUS_BOT_DEBUG, false)
BOT_SIGHT_RANGE   :: f32(34.0)
BOT_TURN_RATE     :: f32(5.5)   // rad/s toward aim
BOT_AIM_NOISE     :: f32(0.055) // rad
BOT_PROBE_DIST    :: f32(1.7)
BOT_LOOK_AHEAD_M  :: f32(10.0)  // how much of the way ahead has to be open to walk straight at it

// How close a bot gets before it switches from travelling to working a
// tower. Working means walking up to the rock: the pick only reaches
// PICK_REACH_M, so a mining bot circles just off the face (BOT_PICK_STAND_M).
BOT_MINE_STANDOFF :: f32(9.0)
BOT_PICK_STAND_M  :: f32(0.7)
BOT_ORBIT_STEP    :: f32(0.6)   // rad
// Bots aim low on purpose. Chewing the base undercuts the tower and drops the
// whole top of it, which is both the efficient way to mine and the reason they
// look like they know what they are doing. A metre of height costs as much as
// this many metres of distance when a bot picks which bump to swing at.
BOT_MINE_LOW_BIAS :: f32(0.6)

// How far a bot goes out of its way for loose rock, how close an enemy has to
// be before it would rather fight, and how long it tries for one rock.
BOT_ROCK_RANGE    :: f32(11.0)
BOT_ROCK_THREAT   :: f32(13.0)
BOT_ROCK_PATIENCE :: f32(4.0)
// Rocks lying within reach before a bot puts the pick down for them. Once it
// has started it clears up the lot.
BOT_ROCK_PILE     :: 4
// Where a bot stands to shoot into its crusher, out in front of it.
BOT_SHOOT_STAND_M :: f32(5.6)

// ---------------------------------------------------------------------------
// Roster management

bots_count_per_team :: proc(server: ^Server) -> [TEAM_COUNT]int {
	counts: [TEAM_COUNT]int
	for i in 0..<MAX_BOTS {
		if server.bots[i].active {
			idx := team_index(server.bots[i].team)
			if idx >= 0 {
				counts[idx] += 1
			}
		}
	}
	return counts
}

// Keep each team at server.bots_per_team bots, independent of human count.
bots_rebalance :: proc(server: ^Server) {
	current := bots_count_per_team(server)

	for team in TEAMS {
		ti := team_index(team)
		desired := server.bots_per_team

		// Too many: retire bots on this team (prefer dead ones)
		for current[ti] > desired {
			victim := -1
			for i in 0..<MAX_BOTS {
				b := &server.bots[i]
				if b.active && b.team == team {
					if victim < 0 || server.world.characters[b.id].dead {
						victim = i
					}
				}
			}
			if victim < 0 {
				break
			}
			entity_destroy(&server.world, server.bots[victim].id)
			server.bots[victim] = {}
			current[ti] -= 1
		}

		// Too few: spawn
		for current[ti] < desired {
			slot := -1
			for i in 0..<MAX_BOTS {
				if !server.bots[i].active {
					slot = i
					break
				}
			}
			if slot < 0 {
				break
			}
			spawn := team_spawn_position(team, 5 + current[ti])
			yaw := team_spawn_yaw(team)
			id := entity_spawn(&server.world, spawn, team, yaw)
			if id == INVALID_ENTITY {
				break
			}
			player_name_set(&server.world.names[id], fmt.tprintf("Wisp-%02d", id))
			b := &server.bots[slot]
			b^ = Bot{active = true, id = id, team = team, think_offset = slot}
			bot_reset_ai(b)
			b.aim_yaw = yaw
			current[ti] += 1
		}
	}
}

bot_reset_ai :: proc(b: ^Bot) {
	b.mode = .Travel
	b.rock = -1
	b.rock_ignore = 0
	b.objective = -1
	b.objective_timer = 0
	b.target = INVALID_ENTITY
	b.target_timer = 0
	b.strafe_dir = rand.float32() < 0.5 ? -1 : 1
	b.strafe_timer = rand.float32_range(0.6, 1.5)
	b.steer = 0
	b.steer_timer = 0
	b.orbit_phase = rand.float32_range(0, 6.283)
	b.cast_timer = rand.float32_range(0.4, 1.2)
	b.charge_spell = .None
	b.charge_time = 0
	b.jump_timer = rand.float32_range(1, 4)
	b.aim_err_timer = 0
}

// ---------------------------------------------------------------------------
// Per-tick AI

bots_tick :: proc(server: ^Server, dt: f32) {
	if server.match.state == .Ended {
		// Celebrate: stand still
		for i in 0..<MAX_BOTS {
			b := &server.bots[i]
			if b.active {
				in_ := server.world.inputs[b.id]
				in_.move_fwd = 0
				in_.move_str = 0
				in_.jump = false
				in_.cast_spell = .None
				server.world.inputs[b.id] = in_
			}
		}
		return
	}

	for i in 0..<MAX_BOTS {
		b := &server.bots[i]
		if !b.active {
			continue
		}
		char, ok := entity_get_character(&server.world, b.id)
		if !ok {
			b.active = false
			continue
		}
		if char.dead {
			server.world.inputs[b.id] = Input_State{yaw = char.yaw}
			b.target = INVALID_ENTITY
			b.mode = .Travel
			b.rock = -1
			// Dying drops the wind-up, and with it the orb in the hand.
			b.charge_spell = .None
			b.charge_time = 0
			beam_quench(&server.world, b.id)
			continue
		}
		bot_update(server, b, char, dt)
	}
}

@(private = "file")
bot_update :: proc(server: ^Server, b: ^Bot, char: Character_State, dt: f32) {
	eye := character_eye_position(char)

	// --- Objective -------------------------------------------------------
	b.objective_timer -= dt
	if b.objective < 0 || b.objective_timer <= 0 || bot_objective_done(server, b) {
		b.objective = bot_pick_objective(server, b, char.pos)
		b.objective_timer = rand.float32_range(2.5, 4.5)
	}
	obj := &server.towers.towers[clamp_int(b.objective, 0, MAX_PYLONS - 1)]
	obj_pos := obj.base
	to_obj := obj_pos - char.pos
	to_obj.z = 0
	obj_dist := len_vec3(to_obj)

	// Inside this, the bot is working the tower and walks in to the face.
	// Hysteresis so a bot at the boundary does not flicker.
	stand := obj.design_radius + BOT_MINE_STANDOFF
	haul := carry_total(char.carrying_ore)
	if haul >= CARRY_DUMP_THRESHOLD || (b.mode == .Dump && haul > 0) {
		b.mode = .Dump
	} else if obj_dist < stand {
		b.mode = .Mine
	} else if obj_dist > stand * 1.25 {
		b.mode = .Travel
	}
	b.mine_point = bot_mine_point(obj, eye)

	// --- Target ----------------------------------------------------------
	b.target_timer -= dt
	if b.target_timer <= 0 {
		b.target = bot_find_target(server, b, eye)
		b.rock = bot_find_rock(server, b, char, eye, haul)
		b.target_timer = 0.25
	}
	have_target := false
	if b.target != INVALID_ENTITY {
		if entity_alive(&server.world, b.target) {
			t := server.world.characters[b.target]
			b.target_pos = t.pos
			b.target_vel = t.vel
			have_target = true
		} else {
			b.target = INVALID_ENTITY
		}
	}

	// Loose rock comes first unless somebody is close enough to be trouble.
	b.rock_ignore -= dt
	collecting := b.rock >= 0 && server.chunks.chunks[b.rock].active && b.charge_spell == .None &&
		!(have_target && len2_vec3(b.target_pos - char.pos) < BOT_ROCK_THREAT * BOT_ROCK_THREAT)
	rock_pos: vec3
	if collecting {
		rock_pos = server.chunks.chunks[b.rock].pos
		have_target = false
		if haul > b.rock_haul + 0.5 {
			b.rock_timer = 0
		}
		b.rock_timer += dt
		if b.rock_timer > BOT_ROCK_PATIENCE {
			b.rock = -1
			b.rock_ignore = 6
			collecting = false
		}
	} else {
		b.rock_timer = 0
	}
	b.rock_haul = haul

	// Lined up on the crusher with something to give it.
	shoot_yaw, shoot_pitch: f32
	shooting := false
	if b.mode == .Dump && !collecting {
		stand := bot_shoot_stand(b)
		off := vec3{stand.x - char.pos.x, stand.y - char.pos.y, 0}
		if len2_vec3(off) < 1.6 * 1.6 {
			shoot_yaw, shoot_pitch, shooting = shoot_aim_at_crusher(eye, b.team)
		}
	}
	if shooting {
		have_target = false
	}

	// A bot is mining when it is stood at its tower with nothing else to do.
	// Decided before movement because it changes where the bot wants to be.
	b.mining = b.mode == .Mine && !collecting && tower_standing(&server.towers, obj.pylon_id) &&
		tower_mineable_by(obj, b.team)

	// --- Movement direction ----------------------------------------------
	move_dir := vec3{}
	if collecting {
		d := vec3{rock_pos.x - char.pos.x, rock_pos.y - char.pos.y, 0}
		if len2_vec3(d) > 2.0 * 2.0 {
			move_dir = norm_vec3(d)
		}
	} else if b.mode == .Dump {
		home := bot_shoot_stand(b)
		if shooting {
			d := vec3{home.x - char.pos.x, home.y - char.pos.y, 0}
			if len2_vec3(d) > 0.5 * 0.5 {
				move_dir = norm_vec3(d) * 0.5
			}
		} else {
			move_dir = bot_path_dir(char.pos, home, MAX_PYLONS + team_index(b.team))
		}
	} else if b.mode == .Travel {
		move_dir = bot_path_dir(char.pos, obj_pos, int(obj.pylon_id))
	} else {
		// Circle the tower just off the face, inside pick reach, so bots
		// working the same rock spread around it instead of stacking on one
		// face. Slowly: the pick only bites while the rock stays in front.
		//
		// The walk there goes round: the next step is never more than
		// BOT_ORBIT_STEP further along, because the straight line to the far
		// side is through the rock, and a bot that takes it ends up wedged
		// under the bumps.
		b.orbit_phase = wrap_angle(b.orbit_phase + dt * 0.25)
		here := math.atan2(-to_obj.y, -to_obj.x)
		at := here + clampf(wrap_angle(b.orbit_phase - here), -BOT_ORBIT_STEP, BOT_ORBIT_STEP)
		goal := obj_pos + vec3{math.cos(at), math.sin(at), 0} * (tower_outer_radius(obj) + BOT_PICK_STAND_M)
		d := vec3{goal.x - char.pos.x, goal.y - char.pos.y, 0}
		if len2_vec3(d) > 0.6 * 0.6 {
			move_dir = norm_vec3(d) * 0.6
		}
	}

	// Combat footwork: strafe, and back off if too close. A dump run keeps
	// walking home — fighting in the lane with a full bag never banks.
	if have_target && b.mode != .Dump {
		b.strafe_timer -= dt
		if b.strafe_timer <= 0 {
			b.strafe_dir = -b.strafe_dir
			b.strafe_timer = rand.float32_range(0.7, 1.6)
		}
		to_t := vec3{b.target_pos.x - char.pos.x, b.target_pos.y - char.pos.y, 0}
		tdist := len_vec3(to_t)
		if tdist > 0.01 {
			tdir := to_t / tdist
			side := vec3{-tdir.y, tdir.x, 0} * b.strafe_dir
			move_dir += side * 0.8
			if tdist < 7 && b.mode != .Mine {
				move_dir -= tdir * 0.6
			}
			if b.mode == .Travel && tdist < 16 {
				// Don't blindly run past a fight
				move_dir *= 0.55
			}
		}
	}

	// Is the bot simply walking its path? A dump run is even with an enemy in
	// sight; anybody else stops to fight.
	on_path := !shooting && !collecting && (b.mode == .Dump || (b.mode == .Travel && !have_target))

	// Stuck detection: barely moving while trying to travel
	b.stuck_timer += dt
	if b.stuck_timer >= 1.5 {
		moved := len_vec3(vec3{char.pos.x - b.stuck_pos.x, char.pos.y - b.stuck_pos.y, 0})
		if on_path && moved < 0.8 {
			b.steer = b.steer == 0 ? (rand.float32() < 0.5 ? -1 : 1) : -b.steer
			b.steer_timer = 1.2
			b.jump_timer = 0
		}
		b.stuck_pos = char.pos
		b.stuck_timer = 0
	}

	// Local obstacle steering: when the path ahead is blocked, commit to a
	// side for a while (re-randomizing every probe makes bots oscillate).
	// A bot on its path is already being walked round everything there is, so
	// it is only turned aside when the stuck check above says so.
	b.steer_timer -= dt
	if on_path {
		if b.steer_timer <= 0 {
			b.steer = 0
		}
		move_dir = rotate_xy(move_dir, 0.9 * b.steer)
	} else if len2_vec3(move_dir) > 0.01 {
		md := norm_vec3(move_dir)
		probe := char.pos + md * BOT_PROBE_DIST + vec3{0, 0, 0.6}
		if !world_point_free(probe, 0.35) {
			if b.steer == 0 || b.steer_timer <= 0 {
				left := rotate_xy(md, 0.9)
				right := rotate_xy(md, -0.9)
				lf := world_point_free(char.pos + left * BOT_PROBE_DIST + vec3{0, 0, 0.6}, 0.35)
				rf := world_point_free(char.pos + right * BOT_PROBE_DIST + vec3{0, 0, 0.6}, 0.35)
				if lf && !rf {
					b.steer = 1
				} else if rf && !lf {
					b.steer = -1
				} else if b.steer == 0 {
					b.steer = rand.float32() < 0.5 ? -1 : 1
				}
				b.steer_timer = 1.0
			}
		} else if b.steer_timer <= 0 {
			b.steer = 0
		}
		if b.steer != 0 {
			move_dir = rotate_xy(md, 0.9 * b.steer) * len_vec3(move_dir)
		}
	}

	// --- Aim -------------------------------------------------------------
	desired_yaw := char.yaw
	desired_pitch: f32 = 0
	if have_target {
		b.aim_err_timer -= dt
		if b.aim_err_timer <= 0 {
			b.aim_err_yaw = rand.float32_range(-BOT_AIM_NOISE, BOT_AIM_NOISE)
			b.aim_err_pitch = rand.float32_range(-BOT_AIM_NOISE, BOT_AIM_NOISE) * 0.6
			b.aim_err_timer = rand.float32_range(0.3, 0.6)
		}
		chest := b.target_pos + vec3{0, 0, CHARACTER_HEIGHT_M * 0.55}
		dist := len_vec3(chest - eye)

		// Aim for the spell that is actually about to be cast: they differ
		// enough in speed and drop that one shared lead misses with all of them.
		// Anything that is not a projectile lands where the bot is looking, so
		// it gets no lead at all.
		if b.next_spell == .None {
			b.next_spell = bot_pick_spell(server, b, char, dist)
		}
		aim_spell := b.charge_spell != .None ? b.charge_spell : b.next_spell
		lead := chest
		if aim_spell == .None || SPELL_DEFS[aim_spell].payload == .Projectile {
			aim_def := &SPELL_DEFS[aim_spell == .None ? .Arcane_Missile : aim_spell]
			flight := dist / max(aim_def.proj_speed, 1)
			lead = chest + b.target_vel * flight * 0.8
			lead.z -= 0.5 * PROJECTILE_GRAVITY_Z * aim_def.proj_gravity * flight * flight
		}

		d := lead - eye
		hd := math.sqrt(d.x * d.x + d.y * d.y)
		desired_yaw = math.atan2(d.y, d.x) + b.aim_err_yaw
		desired_pitch = math.atan2(d.z, hd) + b.aim_err_pitch
	} else if collecting {
		b.next_spell = .None
		d := rock_pos - eye
		desired_yaw = math.atan2(d.y, d.x)
		desired_pitch = math.atan2(d.z, math.sqrt(d.x * d.x + d.y * d.y))
	} else if shooting {
		b.next_spell = .None
		desired_yaw = shoot_yaw
		desired_pitch = shoot_pitch
	} else if b.mining {
		// Rock does not dodge, so there is no lead and no aim error worth
		// modelling -- just look at the spot being cut.
		b.next_spell = .None
		d := b.mine_point - eye
		hd := math.sqrt(d.x * d.x + d.y * d.y)
		desired_yaw = math.atan2(d.y, d.x)
		desired_pitch = math.atan2(d.z, hd)
	} else {
		b.next_spell = .None
		if len2_vec3(move_dir) > 0.01 {
			desired_yaw = math.atan2(move_dir.y, move_dir.x)
		}
	}

	// Smooth turn
	yaw_diff := wrap_angle(desired_yaw - b.aim_yaw)
	max_step := BOT_TURN_RATE * dt
	b.aim_yaw = wrap_angle(b.aim_yaw + clampf(yaw_diff, -max_step, max_step))
	pitch_diff := desired_pitch - b.aim_pitch
	b.aim_pitch = clampf(b.aim_pitch + clampf(pitch_diff, -max_step, max_step), -1.2, 1.2)

	when BOT_DEBUG_STUCK {
		if abs(char.pos.x - 33) < 1.5 && abs(char.pos.y + 16) < 1.5 && server.tick_id % 30 == 0 {
			server_log("[BotDbg] id=%d pos=(%.2f,%.2f) mode=%v tgt=%d steer=%.0f st=%.2f move=(%.2f,%.2f) obj=%d",
				b.id, char.pos.x, char.pos.y, b.mode, b.target, b.steer, b.steer_timer, move_dir.x, move_dir.y, b.objective)
		}
	}

	// --- Build input -----------------------------------------------------
	look := camera_forward(b.aim_yaw, 0)
	right := camera_right(b.aim_yaw)
	fwd := dot_vec3(move_dir, look)
	str := dot_vec3(move_dir, right)
	mag := math.sqrt(fwd * fwd + str * str)
	if mag > 1 {
		fwd /= mag
		str /= mag
	}

	b.jump_timer -= dt
	jump := false
	if b.jump_timer <= 0 {
		b.jump_timer = rand.float32_range(2.5, 6.0)
		jump = (b.mode == .Travel || b.mode == .Dump) && !have_target && !shooting && !collecting && rand.float32() < 0.35
	}
	if b.steer != 0 && b.steer_timer > 0.65 && rand.float32() < 0.02 {
		jump = true
	}

	// Hold sprint through a bar that is already running. A fresh one waits
	// for the same reserve the sim demands, or the bot walks in place at 0.
	sprint := (b.mode == .Travel || b.mode == .Dump) && !have_target && !shooting && !collecting &&
		char.stamina > 0 && (char.sprint_active || char.stamina >= STAMINA_SPRINT_MIN)

	input := Input_State{
		move_fwd = fwd,
		move_str = str,
		jump     = jump,
		sprint   = sprint,
		yaw      = b.aim_yaw,
		pitch    = b.aim_pitch,
		vacuum   = collecting && len2_vec3(rock_pos - eye) < (VACUUM_REACH + 1.5) * (VACUUM_REACH + 1.5),
		drop     = shooting && abs(yaw_diff) < 0.04 && abs(pitch_diff) < 0.04,
	}
	server.world.inputs[b.id] = input

	// --- Cast ------------------------------------------------------------
	// Bots wind up the same way players do: commit to a spell, hold it for its
	// cast time while tracking, then release at full charge. Losing the target
	// mid-wind-up drops the charge, so they telegraph just like a player does.
	b.cast_timer -= dt
	if b.charge_spell != .None && SPELL_DEFS[b.charge_spell].payload == .Beam {
		// A beam is held rather than released: light it, keep it on the target
		// for a burst, and let go when the burst is up, the target is gone, or
		// the server has already put it out for want of mana.
		if b.charge_time == 0 && !beam_light(&server.world, b.id, b.charge_spell) {
			b.charge_spell = .None
			b.cast_timer = 0.3
		} else {
			b.charge_time += dt
			lit := spell_state_beaming(&server.world.spell_states[b.id])
			// The burst length exists so a bot does not stand in the open
			// lasering one player forever.
			if !have_target || !lit || b.charge_time >= b.beam_hold {
				beam_quench(&server.world, b.id)
				b.charge_spell = .None
				b.charge_time = 0
				b.cast_timer = rand.float32_range(0.6, 1.2)
			}
		}
	} else if b.charge_spell != .None {
		// A self-cast needs neither a target nor settled aim, so a bot that is
		// backing out of a fight can still finish the heal it started.
		self_cast := SPELL_DEFS[b.charge_spell].payload == .Heal || SPELL_DEFS[b.charge_spell].payload == .Transfer
		if !have_target && !self_cast {
			b.charge_spell = .None
			b.charge_time = 0
			b.cast_timer = 0.2
		} else {
			b.charge_time += dt
			def := &SPELL_DEFS[b.charge_spell]
			// The aim gate can't stall the release forever, or a bot that never
			// settles would hold its charge for the rest of the match.
			aimed := self_cast || abs(yaw_diff) < 0.12
			if b.charge_time >= def.cast_time && (aimed || b.charge_time >= def.cast_time + 0.6) {
				// The cast reads the entity's yaw/pitch, which the sim sets from
				// input next tick; apply our aim now so the shot goes where we look.
				c := server.world.characters[b.id]
				c.yaw = b.aim_yaw
				c.pitch = b.aim_pitch
				server.world.characters[b.id] = c
				ok := server_handle_spell_cast(server, b.id, b.charge_spell, 1.0, server.tick_id, b.target)
				b.charge_spell = .None
				b.charge_time = 0
				b.cast_timer = ok ? rand.float32_range(0.45, 1.0) : 0.15
			}
		}
	} else if b.cast_timer <= 0 && bot_wants_heal(server, b, char) {
		// Healing outranks shooting: a bot this low gets more out of the heal
		// than out of one more missile.
		b.charge_spell = .Friendly_Heal
		b.charge_time = 0
	} else if b.cast_timer <= 0 {
		if spell := bot_pick_transfer(server, b, char); spell != .None && !collecting && !shooting {
			b.charge_spell = spell
			b.charge_time = 0
		} else if have_target && abs(yaw_diff) < 0.12 {
			spell := b.next_spell
			if spell == .None {
				spell = bot_pick_spell(server, b, char, len_vec3(b.target_pos - char.pos))
			}
			b.next_spell = .None
			if spell != .None {
				b.charge_spell = spell
				b.charge_time = 0
				b.beam_hold = rand.float32_range(1.2, 2.4)
			} else {
				b.cast_timer = 0.3
			}
		}
		// A bot at its rock with nobody to fight casts nothing: the pick
		// swings by itself while the hands are empty (mining_pick_tick).
	}

	// A bot times its own wind-up rather than going through the input path a
	// player's charge takes, but the orb a wisp holds up is read off the
	// entity's channel state. Mirror it there or bots would be the only thing
	// in the arena that casts without a telegraph. Beams keep their own
	// channel (beam_light / beam_quench), so leave those alone.
	if SPELL_DEFS[b.charge_spell].payload != .Beam {
		spell_state := &server.world.spell_states[b.id]
		spell_state.channel_spell = b.charge_spell
		spell_state.channel_time = b.charge_time
	}
}

// Which way to walk from `from` to get to `to`. Straight there while the way is
// open, and along flow field `field` (nav_flow.odin) when a crate or a tower is
// in it. The lane graph alone will not do: the towers stand on its centreline.
@(private = "file")
bot_path_dir :: proc(from, to: vec3, field: int) -> vec3 {
	wp := nav_next_waypoint(from, to)
	d := vec3{wp.x - from.x, wp.y - from.y, 0}
	dist := len_vec3(d)
	if dist < 0.01 {
		return {}
	}
	if !nav_flow_line_clear(from, from + d * (min(dist, BOT_LOOK_AHEAD_M) / dist)) {
		if at, ok := nav_flow_ahead(field, from); ok {
			return norm_vec3(vec3{at.x - from.x, at.y - from.y, 0})
		}
	}
	return d / dist
}

// Where this bot shoots from. Each has its own spot so a full team is not
// queueing for one flagstone.
@(private = "file")
bot_shoot_stand :: proc(b: ^Bot) -> vec3 {
	return crusher_to_world(b.team, {BOT_SHOOT_STAND_M, f32(b.think_offset % 5 - 2) * 0.8, 0})
}

// The nearest loose rock this bot has room for and could walk straight to.
@(private = "file")
bot_find_rock :: proc(server: ^Server, b: ^Bot, char: Character_State, eye: vec3, haul: f32) -> int {
	if b.rock_ignore > 0 {
		return -1
	}
	room := CARRY_CAPACITY_MAX - haul
	best := -1
	best_d := BOT_ROCK_RANGE * BOT_ROCK_RANGE
	near := 0
	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &server.chunks.chunks[i]
		if !c.active || c.held || c.in_hopper || c.amount > room || c.pos.z > char.pos.z + 3 {
			continue
		}
		d := len2_vec3(c.pos - char.pos)
		if d < BOT_ROCK_RANGE * BOT_ROCK_RANGE {
			near += 1
		}
		if d < best_d && world_segment_clear(eye, c.pos, 0.3) {
			best_d = d
			best = i
		}
	}
	if near < BOT_ROCK_PILE && b.rock < 0 && b.mode == .Mine {
		return -1
	}
	return best
}

// The bump a bot swings at: the nearest live one, favouring low ones. A fixed
// spot on the column would stall the bot as soon as the pick had cut a hole
// there.
@(private = "file")
bot_mine_point :: proc(t: ^Tower, eye: vec3) -> vec3 {
	best := t.base + vec3{0, 0, 1}
	best_score := max(f32)
	for idx in 0 ..< t.max_count {
		if !t.nodes[idx].alive {
			continue
		}
		p := tower_node_world_pos(t, idx)
		score := len_vec3(p - eye) + max(p.z - t.base.z, 0) * BOT_MINE_LOW_BIAS
		if score < best_score {
			best_score = score
			best = p
		}
	}
	return best
}

@(private = "file")
rotate_xy :: proc(v: vec3, a: f32) -> vec3 {
	c := math.cos(a)
	s := math.sin(a)
	return {c * v.x - s * v.y, s * v.x + c * v.y, v.z}
}

@(private = "file")
bot_objective_done :: proc(server: ^Server, b: ^Bot) -> bool {
	if b.objective < 0 || b.objective >= server.towers.count {
		return true
	}
	p := &server.towers.towers[b.objective]
	// Nothing left to chew, or it was never ours to chew.
	if !tower_standing(&server.towers, p.pylon_id) {
		return true
	}
	return !tower_mineable_by(p, b.team)
}

// Score every pylon and pick the best. Lower is better.
@(private = "file")
bot_pick_objective :: proc(server: ^Server, b: ^Bot, pos: vec3) -> int {
	best := -1
	best_score := f32(1e9)

	for i in 0..<server.towers.count {
		p := &server.towers.towers[i]
		// Your own ore is off limits, and a stump has nothing to give.
		if !tower_mineable_by(p, b.team) || !tower_standing(&server.towers, p.pylon_id) {
			continue
		}
		score := len_vec3(vec3{p.base.x - pos.x, p.base.y - pos.y, 0})

		// The golden pylon pays triple, so it is worth walking past a lane
		// tower for -- but it is also tough, so not worth crossing the map for.
		if p.ore == .Gold {
			score -= 25
		}
		// Finish what someone else started: a tower already half down is closer
		// to shedding its top, which is where the ore comes in quantity.
		score -= (1 - p.intact) * 30

		// Spread bots out, and give each one a standing preference so a team
		// does not move as a single clump.
		friends := 0
		for k in 0..<MAX_BOTS {
			o := &server.bots[k]
			if o.active && o.team == b.team && o.id != b.id && o.objective == i {
				friends += 1
			}
		}
		score += f32(friends) * 20
		score += f32((b.think_offset + i) % 3) * 4

		if score < best_score {
			best_score = score
			best = i
		}
	}
	// Everything mineable is gone: hold the centre, which is where it will come
	// back first.
	return best < 0 ? 0 : best
}

@(private = "file")
bot_find_target :: proc(server: ^Server, b: ^Bot, eye: vec3) -> Entity_ID {
	best := INVALID_ENTITY
	best_d := BOT_SIGHT_RANGE * BOT_SIGHT_RANGE
	for i in 1..<MAX_ENTITIES {
		id := Entity_ID(i)
		if id == b.id || !entity_alive(&server.world, id) {
			continue
		}
		if !teams_are_enemies(b.team, server.world.teams[i]) {
			continue
		}
		tpos := server.world.characters[i].pos
		d2 := len2_vec3(tpos - eye)
		if d2 >= best_d {
			continue
		}
		chest := tpos + vec3{0, 0, CHARACTER_HEIGHT_M * 0.55}
		if !world_segment_clear(eye, chest, 0.8) {
			continue
		}
		best = id
		best_d = d2
	}
	return best
}

// Hurt enough that the mend is worth the wind-up, and only while the heal
// would really land -- spell_castable keeps bots off a heal they cannot pay for.
@(private = "file")
bot_wants_heal :: proc(server: ^Server, b: ^Bot, char: Character_State) -> bool {
	if char.health > HEALTH_MAX * 0.45 {
		return false
	}
	return spell_castable(.Friendly_Heal, char, server.world.spell_states[b.id].cooldowns[.Friendly_Heal])
}

// Stamina feeds mana when the bar is too low to keep casting. Health feeds
// stamina only when a sprint cannot start and the bot can spare the health;
// below the heal threshold they mend instead of spending their last bar.
@(private = "file")
bot_pick_transfer :: proc(server: ^Server, b: ^Bot, char: Character_State) -> Spell_ID {
	cds := &server.world.spell_states[b.id].cooldowns
	if char.mana < 50 && spell_castable(.Stamina_To_Mana, char, cds[.Stamina_To_Mana]) {
		return .Stamina_To_Mana
	}
	if char.stamina < STAMINA_SPRINT_MIN && char.health > HEALTH_MAX * 0.45 &&
	   spell_castable(.Health_To_Stamina, char, cds[.Health_To_Stamina]) {
		return .Health_To_Stamina
	}
	return .None
}

// Offence only: the chosen spell also drives the aim lead, so a self-cast has
// no business in here.
@(private = "file")
bot_pick_spell :: proc(server: ^Server, b: ^Bot, char: Character_State, dist: f32) -> Spell_ID {
	cds := &server.world.spell_states[b.id].cooldowns
	r := rand.float32()
	// The bolt cannot be dodged, so a bot that can afford it reaches for it
	// first at mid range, where a lance would take long enough to arrive to be
	// sidestepped. Point blank it is a waste of the wind-up.
	if dist > 8 && dist < SPELL_DEFS[.Call_Lightning].range - 3 && cds[.Call_Lightning] <= 0 &&
	   char.mana >= SPELL_DEFS[.Call_Lightning].mana_cost && r < 0.3 {
		return .Call_Lightning
	}
	// The orb is a mid-range lob now that its speed is doubled, and the lance
	// is too slow to connect across the map.
	if dist < 26 && cds[.Arcane_Orb] <= 0 && char.mana >= SPELL_DEFS[.Arcane_Orb].mana_cost && r < 0.4 {
		return .Arcane_Orb
	}
	if dist < 24 && cds[.Frost_Lance] <= 0 && char.mana >= SPELL_DEFS[.Frost_Lance].mana_cost && r < 0.6 {
		return .Frost_Lance
	}
	// The beam wants a steady hand, which a bot only has up close, and enough
	// mana behind it that the burst is worth the lock-on it telegraphs.
	if dist < 12 && cds[.Thunderbolt] <= 0 && char.mana >= 45 && r < 0.85 {
		return .Thunderbolt
	}
	if cds[.Arcane_Missile] <= 0 && char.mana >= SPELL_DEFS[.Arcane_Missile].mana_cost {
		return .Arcane_Missile
	}
	return .None
}
