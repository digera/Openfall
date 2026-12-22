package main

import "core:math"

// Vacuums and what comes back out of them. Reach, speeds and the rule for when
// one may run are in src/vacuum.odin, where the client can see them.

vacuum_tick :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World, world: ^Entity_World, dt: f32) {
	if chunks.count == 0 {
		return
	}
	// Who is running one, worked out once.
	Puller :: struct {
		id:       int,
		eye, fwd: vec3,
		vel:      vec3,
		room:     f32,
	}
	pullers: [MAX_ENTITIES]Puller
	n := 0
	for i in 1 ..< MAX_ENTITIES {
		id := Entity_ID(i)
		team := world.teams[i]
		if !entity_alive(world, id) || team == .None || team == .Spectator {
			continue
		}
		char := world.characters[i]
		if !vacuum_running(world.inputs[i], world.spell_states[i].channel_spell, char.dead) {
			continue
		}
		pullers[n] = {
			id   = i,
			eye  = character_eye_position(char),
			fwd  = camera_forward(char.yaw, char.pitch),
			vel  = char.vel,
			room = CARRY_CAPACITY_MAX - carry_total(char.carrying_ore),
		}
		n += 1
	}
	if n == 0 {
		return
	}

	for ci in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[ci]
		if !c.active || c.held || c.in_hopper {
			continue
		}
		// Two vacuums on one rock: the nearer has it.
		best := -1
		best_d := max(f32)
		for k in 0 ..< n {
			p := &pullers[k]
			if c.amount > p.room + 0.01 || !vacuum_in_cone(p.eye, p.fwd, c.pos) {
				continue
			}
			d := len2_vec3(c.pos - p.eye)
			if d < best_d && world_segment_clear(p.eye, c.pos, 0.35) {
				best_d = d
				best = k
			}
		}
		if best < 0 {
			continue
		}
		p := &pullers[best]
		mouth := vacuum_mouth(p.eye, p.fwd)
		to := mouth - c.pos
		l := len_vec3(to)
		if l < VACUUM_GULP_R {
			slot := ore_index_of(c.ore)
			world.characters[p.id].carrying_ore[slot] += c.amount
			p.room -= c.amount
			if SERVER_VERBOSE {
				server_log("[Ore] %d took in %.0f %s (%.0f / %.0f)", p.id, c.amount, ore_name(c.ore),
					CARRY_CAPACITY_MAX - p.room, CARRY_CAPACITY_MAX)
			}
			ore_chunk_consume(chunks, ci)
			continue
		}
		// Steer it at the mouth, along with whoever is holding the vacuum, and
		// take its weight off so it does not drag along the floor.
		want := to / l * VACUUM_SPEED + p.vel
		dv := want - c.vel
		dl := len_vec3(dv)
		if step := VACUUM_ACCEL * dt; dl > step {
			dv *= step / dl
		}
		rock_set_velocity(phys, chunks, ci, c.vel + dv + vec3{0, 0, CHUNK_GRAVITY * dt})
	}
}

// Fire rocks while G is held. They leave down the crosshair at a fixed speed,
// whatever the legs are doing, so an arc learned standing still works on the
// move.
shoot_tick :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World, world: ^Entity_World, dt: f32) {
	for i in 1 ..< MAX_ENTITIES {
		phys.shoot_cd[i] = max(phys.shoot_cd[i] - dt, 0)
		id := Entity_ID(i)
		if !world.inputs[i].drop || phys.shoot_cd[i] > 0 || !entity_alive(world, id) {
			continue
		}
		char := &world.characters[i]
		// Whichever ore there is most of, so a mixed pack empties evenly.
		kind := carry_dominant(char.carrying_ore)
		k := ore_index_of(kind)
		if k < 0 {
			continue
		}
		if char.carrying_ore[k] < 0.5 {
			char.carrying_ore[k] = 0
			continue
		}
		amt := carry_next_rock(char.carrying_ore[k])
		eye := character_eye_position(char^)
		// This tick's look, not last tick's: the body has not been stepped yet.
		fwd := camera_forward(world.inputs[i].yaw, world.inputs[i].pitch)
		r := ore_chunk_radius_for(amt)

		// Out in front of the body, or as far in front as there is room: with
		// a nose against the wall it still has to come out on this side of it.
		at := vacuum_mouth(eye, fwd) + fwd * 0.45
		if !world_segment_clear(eye, at + fwd * r, 0.1) {
			at = eye + fwd * 0.05
		}
		if ore_chunk_spawn(chunks, kind, at, amt, fwd * SHOOT_SPEED) == nil {
			continue
		}
		char.carrying_ore[k] -= amt
		phys.shoot_cd[i] = SHOOT_INTERVAL
	}
}

// Where to look from `eye` to put rocks in a crusher. ok is false from too far
// away.
shoot_aim_at_crusher :: proc(eye: vec3, team: Team_ID) -> (yaw, pitch: f32, ok: bool) {
	to := crusher_mark(team) - eye
	dist := math.sqrt(to.x * to.x + to.y * to.y)
	yaw = math.atan2(to.y, to.x)
	// The rock starts a stride in front of the eye and a little below it.
	pitch, ok = shoot_pitch_for(dist - 0.9, to.z)
	return
}
