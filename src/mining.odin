package main

import "core:fmt"

// Turning towers into ore with the pickaxe.
//
// Spells do not mine. Every living body has a pick (src/pickaxe.odin): with
// rock it may mine under the crosshair and in reach, and no spell in hand, the
// pick swings on its own cadence and each slam takes one bump's worth of
// damage off the bump it hit. The stroke clock here is the one the client
// runs to draw the swing; the server's is the one that counts.

Mining_State :: struct {
	picks: [MAX_ENTITIES]Pick_State,
}

mining_reset :: proc(state: ^Mining_State) {
	for &p in state.picks {
		pick_reset(&p)
	}
}

// Is this body mid-swing? Sent in the snapshot so everyone else can draw it.
mining_swinging :: proc(state: ^Mining_State, id: Entity_ID) -> bool {
	if state == nil || int(id) <= 0 || int(id) >= MAX_ENTITIES {
		return false
	}
	return pick_swinging(state.picks[id])
}

// One tick of every body's pick.
//
// Runs after the beams and the casts so a spell picked up this tick already
// holds the pick, and before the tower tick so a strike that cuts a column is
// resolved in the tick it landed.
mining_pick_tick :: proc(
	state:   ^Mining_State,
	towers:  ^Tower_World,
	world:   ^Entity_World,
	dt:      f32,
	allowed: bool,
) {
	for i in 1 ..< MAX_ENTITIES {
		id := Entity_ID(i)
		p := &state.picks[i]
		team := world.teams[i]
		if towers == nil || !allowed || !entity_alive(world, id) || team == .None || team == .Spectator {
			pick_reset(p)
			continue
		}
		char := world.characters[i]
		eye := character_eye_position(char)
		dir := camera_forward(char.yaw, char.pitch)
		at, dist, tower_id, node_id, ready := pick_aim(towers, eye, dir, team)
		casting := world.spell_states[i].channel_spell != .None || pack_in_hand(world.inputs[i])
		if !pick_step(p, dt, ready, casting) || !ready {
			// No slam this tick, or the head came down on nothing: the swing
			// carried on after the rock left the crosshair.
			continue
		}
		// A body in front of the rock shields it: you cannot dig through a
		// player standing against the tower, or through the wave that walked
		// in to defend it -- which is the whole point of sending one.
		if body_blocks_pick(world, id, eye, dir, dist) {
			continue
		}
		if _, _, blocked := minion_raycast(g_minions, team, eye, dir, dist); blocked {
			continue
		}
		ore, ok := tower_strike(towers, tower_id, node_id, at, PICK_DAMAGE, id, team)
		if !ok {
			continue
		}
		tower_credit_ore(towers, tower_id, ore)
	}
}

// Is a hostile body between the miner's eye and the rock at `dist`?
@(private = "file")
body_blocks_pick :: proc(world: ^Entity_World, miner: Entity_ID, origin, dir: vec3, dist: f32) -> bool {
	team := world.teams[miner]
	for i in 1 ..< MAX_ENTITIES {
		id := Entity_ID(i)
		if id == miner || !entity_alive(world, id) {
			continue
		}
		if !teams_are_enemies(team, world.teams[i]) {
			continue
		}
		if _, ok := ray_cylinder_hit(origin, dir, world.characters[i].pos, CHARACTER_RADIUS_M, character_height(world.characters[i]), dist); ok {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Harvest + Carry

// Shared across all ore kinds. A gold rock is 18 and a lane rock is 8, so a
// full pack is a dozen ordinary rocks or half as many prize ones: you can stay
// out for a real haul, but you cannot clear the floor.
CARRY_CAPACITY_MAX :: f32(100.0)

// Linear slow from 1.0 empty to CARRY_SPEED_MIN at a full pack. Load and
// speed share CARRY_CAPACITY_MAX, so a bigger haul always costs more legs.
// Applied in the shared simulation step so bots, players and client
// prediction all feel the same weight.
CARRY_SPEED_MIN :: f32(0.60)

// Full haul saturates a u8. 100.0 packs as 255, ~0.4 unit resolution, four
// bytes for four kinds instead of sixteen floats that would blow the MTU.
CARRY_WIRE_SCALE :: f32(2.55)

// Bots turn for home once they are holding most of a pack, and stay at the
// crusher until the pack is empty.
CARRY_DUMP_THRESHOLD :: f32(60.0)

carry_total :: proc(carry: [ORE_COUNT]f32) -> f32 {
	sum := f32(0)
	for amt in carry {
		sum += amt
	}
	return sum
}

carry_dominant :: proc(carry: [ORE_COUNT]f32) -> Ore_Kind {
	kind := Ore_Kind.None
	best := f32(0)
	for k in 0 ..< ORE_COUNT {
		if carry[k] > best {
			best = carry[k]
			kind = ore_from_index(k)
		}
	}
	return kind
}

carry_speed_mult :: proc(carry: [ORE_COUNT]f32) -> f32 {
	load := saturate(carry_total(carry) / CARRY_CAPACITY_MAX)
	return lerpf(1.0, CARRY_SPEED_MIN, load)
}

mining_report :: proc(towers: ^Tower_World) {
	fmt.print("[Tower] standing:")
	for i in 0 ..< towers.count {
		t := &towers.towers[i]
		fmt.printf(" %d:%s %.0f%%", i, ore_name(t.ore), t.intact * 100)
	}
	fmt.println()
}
