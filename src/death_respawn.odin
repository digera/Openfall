// Death and respawn
package main

import "core:fmt"
import "core:math"

RESPAWN_DELAY_SEC :: f32(4.0)

entity_tick_death_respawn :: proc(entity_world: ^Entity_World, chunks: ^Ore_Chunk_World, dt: f32) {
	for i in 1..<MAX_ENTITIES {
		if !entity_world.characters[i].active {
			continue
		}
		char := entity_world.characters[i]
		id := Entity_ID(i)
		entity_world.last_attack_age[i] += dt

		if char.health <= 0 && !char.dead {
			char.dead = true
			char.health = 0
			char.vel = {}
			char.respawn_timer = RESPAWN_DELAY_SEC
			// The one death transition in the game, so the one place a kill is
			// credited. A body that drops to zero from a beam, a splash it
			// never saw, or three people at once is counted here exactly once.
			combat_record_death(entity_world, id)
			if SERVER_VERBOSE {
				fmt.printf("[Death] Entity %d died\n", i)
			}
		}

		if char.dead {
			// Retry while the body is down: a full chunk pool must not delete
			// the haul. Respawn still clears whatever could not be placed.
			entity_scatter_pack(&char, chunks, id)
			char.respawn_timer -= dt
			if char.respawn_timer <= 0 {
				entity_scatter_pack(&char, chunks, id)
				entity_respawn(&char, entity_world.teams[i], i)
				entity_clear_attacker(entity_world, id)
				entity_world.histories[i] = {}
			}
		}

		entity_world.characters[i] = char
	}
}

// The pack bursts: every rock that was in it is thrown out around the body.
// Leaves on the body whatever the floor had no slot for, so a later tick (or
// the last tick before respawn) can try again instead of silently burning it.
entity_scatter_pack :: proc(char: ^Character_State, chunks: ^Ore_Chunk_World, id: Entity_ID) {
	if chunks == nil {
		return
	}
	n := 0
	for k in 0 ..< ORE_COUNT {
		if char.carrying_ore[k] < 0.5 {
			char.carrying_ore[k] = 0
		}
		for char.carrying_ore[k] > 0 {
			amt := carry_next_rock(char.carrying_ore[k])
			a := f32(n) * 2.4
			at := char.pos + vec3{math.cos(a) * 0.35, math.sin(a) * 0.35, 0.5 + f32(n % 4) * 0.3}
			if ore_chunk_spawn_loose(chunks, ore_from_index(k), at, amt, {math.cos(a), math.sin(a), 0.2}) == nil {
				break
			}
			char.carrying_ore[k] -= amt
			n += 1
		}
	}
	if SERVER_VERBOSE && n > 0 {
		fmt.printf("[Ore] Entity %d dropped %d rocks\n", id, n)
	}
}

// The next rock out of a pack holding this much of one ore. A crumb left over
// goes along with the last whole one rather than coming out as a pebble.
carry_next_rock :: proc(held: f32) -> f32 {
	return held < CHUNK_ORE_SHOT * 1.4 ? held : CHUNK_ORE_SHOT
}

// Reset a character at its team's spawn with full resources.
entity_respawn :: proc(char: ^Character_State, team: Team_ID, slot: int) {
	char.pos = team_spawn_position(team, slot)
	char.vel = {}
	char.wallrun = {}
	char.slide = {}
	char.hop = {}
	char.on_ground = true
	char.health = HEALTH_MAX
	char.mana = MANA_MAX
	char.stamina = STAMINA_MAX
	char.sprint_active = false
	char.slow_ticks = 0
	char.dead = false
	char.respawn_timer = 0
	char.carrying_ore = {}
	// Face the center (look is client-authoritative, so this only sticks for bots)
	if team != .None {
		char.yaw = team_spawn_yaw(team)
	}
}

// A fresh body owes nobody a kill.
entity_clear_attacker :: proc(entity_world: ^Entity_World, id: Entity_ID) {
	if id == INVALID_ENTITY || id >= MAX_ENTITIES {
		return
	}
	entity_world.last_attacker[id] = INVALID_ENTITY
	entity_world.last_attack_spell[id] = .None
}

// Respawn every active entity (round reset).
entity_respawn_all :: proc(entity_world: ^Entity_World) {
	for i in 1..<MAX_ENTITIES {
		if !entity_world.characters[i].active {
			continue
		}
		char := entity_world.characters[i]
		entity_respawn(&char, entity_world.teams[i], i)
		entity_clear_attacker(entity_world, Entity_ID(i))
		entity_world.histories[i] = {}
		entity_world.characters[i] = char
		entity_world.spell_states[i] = {}
		// Keep the yaw in the input so the next tick doesn't snap it back.
		entity_world.inputs[i].yaw = char.yaw
	}
}
