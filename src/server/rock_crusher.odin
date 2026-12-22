package main

import "core:math"

// The working part of a crusher (shape and place: src/crusher.odin).
//
// Rocks lie in the hopper as ordinary bodies until the rolls are free. Then
// the lowest one is taken off the physics and drawn down between them at the
// speed it is being paid for, so what you watch going through is exactly what
// the wallet is getting. It cannot jam: if rocks bridge over the throat, the
// lowest of them is still the lowest, and a colour the team has no room to spend
// is passed over for the lowest one it can.

Crusher :: struct {
	slot:    int,          // rock between the rolls, or -1
	id:      Ore_Chunk_ID,
	left:    f32,          // ore still in it
	from:    vec3,         // where it was when the rolls got it, local
	turn:    f32,          // how far the rolls have come round
	spin:    f32,          // 0..1 of full speed
	waiting: f32,          // seconds the lowest rock has been out of reach
	bought:  int,          // minions this round
}

CRUSHER_SPIN_UP   :: f32(2.2)   // full speed in about half a second
CRUSHER_SPIN_DOWN :: f32(0.8)
CRUSHER_PATIENCE  :: f32(0.5)

crushers_tick :: proc(
	phys:    ^Rock_Physics,
	chunks:  ^Ore_Chunk_World,
	minions: ^Minion_World,
	match:   ^Match,
	dt:      f32,
) {
	// What is in which hopper. Everything else asks this flag instead of the
	// geometry.
	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[i]
		if !c.active || c.held {
			continue
		}
		c.in_hopper = false
		for team in TEAMS {
			if !crusher_in_hopper(team, c.pos) {
				continue
			}
			c.in_hopper = true
			// The hopper swallows what lands in it. Sixteen metres a second
			// into a steel box would otherwise be back out again.
			if len2_vec3(c.vel) > 1 {
				l := crusher_to_local(team, c.pos)
				in_ := crusher_position(team) - c.pos
				damp := max(1 - 9 * dt, 0)
				v := vec3{c.vel.x * damp, c.vel.y * damp, min(c.vel.z, 0.6)}
				if max(abs(l.x), abs(l.y)) > CRUSHER_THROAT {
					v += vec3{in_.x, in_.y, 0} * (6 * dt)
				}
				rock_set_velocity(phys, chunks, i, v)
			}
			break
		}
	}

	for team in TEAMS {
		ti := team_index(team)
		m := &phys.crushers[ti]

		// Bodies first: a slot at the cap may have opened since last tick.
		if match.state == .Active {
			m.bought += minion_buy(minions, match, team)
		}

		// A rock can only leave the rolls by being eaten, but a round reset
		// clears the floor from under them.
		if m.slot >= 0 {
			c := &chunks.chunks[m.slot]
			if !c.active || c.id != m.id {
				m.slot = -1
			}
		}

		low := -1
		if m.slot < 0 {
			low = crusher_lowest(chunks, match, team)
		}
		kind := Ore_Kind.None
		if m.slot >= 0 {
			kind = chunks.chunks[m.slot].ore
		} else if low >= 0 {
			kind = chunks.chunks[low].ore
		}
		// A rock already between the rolls goes all the way through.
		run := kind != .None
		if run {
			m.spin = min(m.spin + CRUSHER_SPIN_UP * dt, 1)
		} else {
			m.spin = max(m.spin - CRUSHER_SPIN_DOWN * dt, 0)
		}
		m.turn = wrap_angle(m.turn + CRUSHER_ROLL_SPEED * m.spin * dt)
		rock_turn_rolls(phys, team, m.spin)
		if !run || m.spin < 0.6 {
			continue
		}

		if m.slot < 0 {
			c := &chunks.chunks[low]
			l := crusher_to_local(team, c.pos)
			// Let it fall in properly before grabbing it, but not for ever.
			ready := l.z < CRUSHER_THROAT_Z + c.radius + 0.12 && len2_vec3(c.vel) < 4
			m.waiting += dt
			if !ready && m.waiting < CRUSHER_PATIENCE {
				continue
			}
			m.waiting = 0
			m.slot = low
			m.id = c.id
			m.left = c.amount
			m.from = l
			c.held = true
			c.in_hopper = true
			c.vel = {}
		}

		c := &chunks.chunks[m.slot]
		bite := min(CRUSHER_RATE * dt, m.left)
		m.left -= bite
		match_credit_ore(match, team, c.ore, bite)

		// Settle over the nip, then go down through it, shaking.
		done := 1 - m.left / max(c.amount, 0.01)
		in_place := saturate(done * 5)
		top := CRUSHER_ROLL_Z + c.radius * 0.95
		l := vec3{
			lerpf(m.from.x, clampf(m.from.x, -0.25, 0.25), in_place),
			lerpf(m.from.y, 0, in_place),
			lerpf(m.from.z, top, in_place) - done * (c.radius * 1.9),
		}
		shake := 0.014 * m.spin
		t := done * c.amount / CRUSHER_RATE
		l.x += math.sin(t * 61) * shake
		l.z += math.sin(t * 47 + 1) * shake
		c.pos = crusher_to_world(team, l)
		axis := box_unrot(&world_solid_boxes[NUM_COVER_BOXES + ti], {1, 0, 0})
		c.rot = rock_quat_norm(rock_quat_mul(rock_quat_axis(axis, math.sin(t * 9) * 0.6 * dt * 8), c.rot))

		if m.left <= 0.001 {
			ore_chunk_consume(chunks, m.slot)
			m.slot = -1
		}
	}
}

// Nowhere to put what this rock would buy: the team is at its cap and already
// owed for more. Gold always goes through, since it is saved up for one body.
@(private = "file")
crusher_stalled :: proc(match: ^Match, ti: int, kind: Ore_Kind) -> bool {
	return kind != .Gold && match.wallets[ti][ore_index_of(kind)] >= CRUSHER_OWED_MAX
}

@(private = "file")
crusher_lowest :: proc(chunks: ^Ore_Chunk_World, match: ^Match, team: Team_ID) -> int {
	best := -1
	best_z := max(f32)
	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[i]
		if c.active && c.in_hopper && !c.held && c.pos.z < best_z && crusher_in_hopper(team, c.pos) &&
		   !crusher_stalled(match, team_index(team), c.ore) {
			best_z = c.pos.z
			best = i
		}
	}
	return best
}
