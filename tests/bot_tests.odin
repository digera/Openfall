package main

// Bots, against the real server code with no network and no clock: whole
// matches are played at full speed and every bot is watched for standing
// still when it has somewhere to be. run_bots.ps1 / run_bots.sh stage this
// with src/*.odin and src/server/*.odin.

import "core:fmt"
import "core:math/rand"

@(private = "file") failures: int

@(private = "file")
expect :: proc(ok: bool, what: string, args: ..any) {
	if !ok { failures += 1 }
	fmt.printf("  %s %s", ok ? "ok  " : "FAIL", what)
	if len(args) > 0 { fmt.print("  "); fmt.print(..args) }
	fmt.println()
}

BOT_WATCH_S  :: 5         // how long a bot is given to get somewhere
BOT_WATCH_M  :: f32(1.5)  // and how far that has to be
BOT_MATCH_S  :: 420

@(private = "file")
Watch :: struct {
	from:  vec3,
	haul:  f32,
	ticks: int, // since `from`, 0 to start afresh
	busy:  bool,
	inside: int, // ticks in a row spent inside something solid
}

// One match with nobody in it but bots. Returns how many bot-seconds were
// spent stuck, out of how many were spent alive, the longest any of them was
// embedded in rock, and how many packs each team emptied at home.
@(private = "file")
play :: proc(seed: u64, per_team: int, seconds: int) -> (stuck, alive, inside: int, dumps: [TEAM_COUNT]int) {
	state := rand.create(seed)
	context.random_generator = rand.default_random_generator(&state)

	sv := new(Server)
	defer { rock_physics_shutdown(&sv.rocks); free(sv) }
	assert(server_init(sv, 0))
	sv.bots_per_team = per_team
	bots_rebalance(sv)
	sv.match.state = .Active

	watch: [MAX_BOTS]Watch
	hauls: [MAX_BOTS]f32
	for _ in 0 ..< seconds * 60 {
		server_tick(sv)
		for &b, i in sv.bots {
			if !b.active { continue }
			c := &sv.world.characters[b.id]
			w := &watch[i]
			haul := carry_total(c.carrying_ore)
			// A pack that empties while its owner lives went into the crusher.
			if hauls[i] >= 1 && haul < 1 && !c.dead { dumps[team_index(b.team)] += 1 }
			hauls[i] = haul
			w.inside = !c.dead && simulate_character_blocked(c.pos, character_height(c^)) ? w.inside + 1 : 0
			inside = max(inside, w.inside)
			if c.dead || sv.match.state != .Active { w.ticks = 0; continue }
			if w.ticks == 0 { w.from = c.pos; w.haul = haul; w.busy = false }
			w.ticks += 1
			// Fighting, digging, picking up and shooting are all done on the spot,
			// but a dump run does not stop for a fight.
			w.busy |= (b.target != INVALID_ENTITY && b.mode != .Dump) || mining_swinging(&sv.mining, b.id) || abs(haul - w.haul) > 0.5
			if w.ticks < BOT_WATCH_S * 60 { continue }
			alive += BOT_WATCH_S
			d := c.pos - w.from
			d.z = 0
			if !w.busy && len_vec3(d) < BOT_WATCH_M {
				stuck += BOT_WATCH_S
				r := world_region(c.pos)
				fmt.printf("    stuck: t=%d id=%d %v pos=(%.1f,%.1f,%.1f) r=%.1f %v/%v %v haul=%.0f obj=%d rock=%d steer=%.0f vel=%.2f\n",
					sv.tick_id / 60, b.id, b.team, c.pos.x, c.pos.y, c.pos.z, len_vec3({c.pos.x, c.pos.y, 0}), r.kind, r.team,
					b.mode, haul, b.objective, b.rock, b.steer, len_vec3({c.vel.x, c.vel.y, 0}))
			}
			w.ticks = 0
		}
	}
	return
}

main :: proc() {
	for per_team in ([?]int{1, 3}) {
		for seed in ([?]u64{1, 2, 3}) {
			fmt.printf("[Bots] %d a side, seed %d\n", per_team, seed)
			stuck, alive, inside, dumps := play(seed, per_team, BOT_MATCH_S)
			expect(stuck * 100 <= alive, "under one second in a hundred is spent stuck", stuck, "of", alive)
			expect(inside <= 15, "and nobody is held inside a tower", inside, "ticks")
			expect(dumps.x > 0 && dumps.y > 0 && dumps.z > 0, "every team carries ore home", dumps)
		}
	}
	if failures > 0 {
		fmt.printf("[Bots] %d FAILED\n", failures)
		panic("bot tests failed")
	}
	fmt.println("[Bots] all passed")
}
