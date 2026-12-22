package main

// Rocks, the vacuum and the crusher, against the real server code with no
// network and no clock: run_rocks.ps1 / run_rocks.sh stage this with
// src/*.odin and src/server/*.odin.

import "core:fmt"
import "core:math"
import "core:time"

@(private = "file") failures: int

@(private = "file")
expect :: proc(ok: bool, what: string, args: ..any) {
	if !ok { failures += 1 }
	fmt.printf("  %s %s", ok ? "ok  " : "FAIL", what)
	if len(args) > 0 { fmt.print("  "); fmt.print(..args) }
	fmt.println()
}

@(private = "file") sv: ^Server

@(private = "file")
fresh_server :: proc() {
	if sv != nil {
		rock_physics_shutdown(&sv.rocks)
		free(sv)
	}
	sv = new(Server)
	assert(server_init(sv, 0))
	for i in 0 ..< MAX_BOTS {
		if sv.bots[i].active { entity_destroy(&sv.world, sv.bots[i].id); sv.bots[i] = {} }
	}
	sv.bots_per_team = 0
	sv.match.state = .Active
	sv.minions.wave_timer = 1e6 // no free waves in the way
}

@(private = "file")
run :: proc(seconds: f32) {
	for _ in 0 ..< int(seconds * 60) { server_tick(sv) }
}

@(private = "file")
player :: proc(team: Team_ID, pos: vec3, yaw, pitch: f32) -> Entity_ID {
	id := entity_spawn(&sv.world, pos, team, yaw)
	sv.world.inputs[id] = {yaw = yaw, pitch = pitch}
	return id
}

@(private = "file")
inside_everything :: proc() -> (lost: int, lowest: f32) {
	lowest = 1e9
	for &c in sv.chunks.chunks {
		if !c.active { continue }
		if !rock_over_floor(c.pos) || c.pos.z < 0.02 { lost += 1 }
		lowest = min(lowest, c.pos.z)
	}
	return
}

@(private = "file")
test_wire :: proc() {
	fmt.println("[Rocks] packet")
	worst := f32(0)
	p := new(Server_Rocks_Packet); defer free(p)
	p.tick_id = 123456
	p.count = MAX_ORE_CHUNKS
	for i in 0 ..< MAX_ORE_CHUNKS {
		h := hash_u32(u32(i) * 7919 + 3)
		q := rock_quat_norm({f32(h & 255) - 127, f32((h >> 8) & 255) - 127, f32((h >> 16) & 255) - 127, f32(h >> 24) - 127})
		p.present[i / 8] |= u8(1) << u8(i % 8)
		p.rocks[i] = {slot = u8(i), gen = u8(h), ore = ore_from_index(i % ORE_COUNT), shape = u8(i % ROCK_SHAPES),
			held = i % 5 == 0, radius = 0.32, pos = {f32(i) - 48, 118.5, 3.25}, rot = q}
	}
	buf: [MAX_PACKET_SIZE]u8
	size := serialize_server_rocks(p, buf[:])
	expect(size == ROCKS_WORST_BYTES && size <= MAX_PACKET_SIZE, "a full floor fits one packet", size)
	got, ok := deserialize_server_rocks(buf[:size])
	same := ok && got.count == p.count && got.present == p.present
	for i in 0 ..< int(got.count) {
		a, b := &p.rocks[i], &got.rocks[i]
		same &= a.slot == b.slot && a.gen == b.gen && a.ore == b.ore && a.shape == b.shape && a.held == b.held
		same &= len_vec3(a.pos - b.pos) < 0.02 && abs(a.radius - b.radius) < 0.003
		d := abs(a.rot.x * b.rot.x + a.rot.y * b.rot.y + a.rot.z * b.rot.z + a.rot.w * b.rot.w)
		worst = max(worst, 2 * math.acos(min(d, 1)))
	}
	expect(same, "and comes back as it went")
	expect(worst < 0.01, "rotations to within half a degree", worst)
	_, short_ok := deserialize_server_rocks(buf[:size - 3])
	expect(!short_ok, "a truncated packet is refused")
}

@(private = "file")
test_settle :: proc() {
	fmt.println("[Rocks] a full floor, thrown at the walls")
	fresh_server()
	// The awkward places: every tower, every corner of a base, the lane walls.
	for i in 0 ..< MAX_ORE_CHUNKS {
		team := team_from_index(i % 3)
		d := team_dir(team)
		at := d * (40 + f32(i % 8) * 10) + vec3{0, 0, 2 + f32(i % 5)}
		a := f32(i) * 2.399
		ore_chunk_spawn(&sv.chunks, team_ore(team), at, 8, vec3{math.cos(a), math.sin(a), 0.3} * 16)
	}
	expect(sv.chunks.count == MAX_ORE_CHUNKS, "the pool fills")
	worst: f64
	total: f64
	for _ in 0 ..< 600 {
		t := time.tick_now()
		rock_physics_tick(&sv.rocks, &sv.chunks, &sv.towers, &sv.world, SIMULATION_DT)
		ms := time.duration_milliseconds(time.tick_since(t))
		worst = max(worst, ms); total += ms
	}
	lost, lowest := inside_everything()
	expect(sv.chunks.count == MAX_ORE_CHUNKS && lost == 0, "every rock is still in the arena", sv.chunks.count, lost, lowest)
	asleep := 0
	for &c in sv.chunks.chunks { if c.still > 0 { asleep += 1 } }
	expect(asleep >= MAX_ORE_CHUNKS - 2, "and they have gone to sleep", asleep)
	fmt.printf("  physics: %.3f ms a tick on average, %.2f at worst\n", total / 600, worst)
	pk := rock_build_packet(&sv.rocks, &sv.chunks, 1)
	expect(int(pk.count) <= ROCK_REFRESH_ASLEEP + 4, "so the packet is short", pk.count)

	// One more than there is room for.
	extra := ore_chunk_spawn(&sv.chunks, .Gold, {20, 0, 2}, 18, {})
	expect(extra != nil && sv.chunks.count == MAX_ORE_CHUNKS, "a full floor recycles its oldest rock")

	ore_chunk_world_reset(&sv.chunks); rock_physics_reset(&sv.rocks)
	c := ore_chunk_spawn(&sv.chunks, .Tide, {20, 0, 0.4}, 8, {})
	run(1)
	was := c.pos
	rock_blast({19.5, 0, 0.3}, 4, 8)
	run(1.5)
	expect(len_vec3(c.pos - was) > 1.5, "a blast throws a rock", len_vec3(c.pos - was))
	c.age = CHUNK_LIFETIME - 0.1
	run(0.3)
	expect(!c.active && sv.chunks.count == 0, "unclaimed ore goes back into the ground")
}

@(private = "file")
test_mining :: proc() {
	fmt.println("[Rocks] off a tower")
	fresh_server()
	t := &sv.towers.towers[1]
	eye := t.base + vec3{tower_outer_radius(t) + 0.8, 0, 0}
	id := player(.Beta, eye, PI_F32, -0.1)
	before := t.live_count
	run(8)
	broke := before - t.live_count
	expect(broke > 0 && sv.chunks.count >= broke, "the pick knocks rocks loose, one a bump", broke, sv.chunks.count)
	lost, _ := inside_everything()
	expect(lost == 0, "and they land on the floor beside it")
	expect(carry_total(sv.world.characters[id].carrying_ore) == 0, "with nobody carrying any")
}

@(private = "file")
test_vacuum :: proc() {
	fmt.println("[Rocks] vacuum")
	fresh_server()
	id := player(.Alpha, {20, 0, 0}, 0, -0.35)
	for i in 0 ..< 6 { ore_chunk_spawn(&sv.chunks, .Ember, {23 + f32(i % 3) * 0.5, f32(i / 3) * 0.6 - 0.3, 0.4}, 8, {}) }
	behind := ore_chunk_spawn(&sv.chunks, .Tide, {17, 0, 0.4}, 8, {})
	run(1)
	// Walk through the pile with the vacuum off.
	sv.world.inputs[id].move_fwd = 1
	run(1.2)
	expect(carry_total(sv.world.characters[id].carrying_ore) == 0, "walking over rocks picks nothing up")
	sv.world.inputs[id].move_fwd = 0
	c := sv.world.characters[id]; c.pos = {20, 0, 0}; c.vel = {}; sv.world.characters[id] = c
	for i in 0 ..< MAX_ORE_CHUNKS { if sv.chunks.chunks[i].active && &sv.chunks.chunks[i] != behind { ore_chunk_consume(&sv.chunks, i) } }
	for i in 0 ..< 6 { ore_chunk_spawn(&sv.chunks, .Ember, {23 + f32(i % 3) * 0.5, f32(i / 3) * 0.6 - 0.3, 0.4}, 8, {}) }
	run(1)
	sv.world.inputs[id].vacuum = true
	took := f32(-1)
	for k in 0 ..< 180 {
		server_tick(sv)
		if sv.world.characters[id].carrying_ore[ore_index_of(.Ember)] >= 48 { took = f32(k) / 60; break }
	}
	expect(took > 0, "holding F brings in the pile ahead", took, "s")
	expect(behind.active && sv.world.characters[id].carrying_ore[ore_index_of(.Tide)] == 0, "and leaves the rock behind")

	c = sv.world.characters[id]; c.carrying_ore = {}; c.carrying_ore[0] = 95; sv.world.characters[id] = c
	r := ore_chunk_spawn(&sv.chunks, .Ember, {22.5, 0, 0.4}, 8, {})
	run(1.5)
	expect(r.active && carry_total(sv.world.characters[id].carrying_ore) == 95, "a rock that does not fit stays out")

	c = sv.world.characters[id]; c.health = 0; sv.world.characters[id] = c
	n := sv.chunks.count
	run(0.1)
	total := f32(0)
	for &k in sv.chunks.chunks { if k.active { total += k.amount } }
	expect(sv.chunks.count >= n + 9 && abs(total - 95 - 16) < 0.6, "dying bursts the pack, ore and all", sv.chunks.count - n, total)
}

@(private = "file")
test_crusher :: proc(team: Team_ID, from: f32) -> bool {
	fresh_server()
	stand := crusher_to_world(team, {from, 0, 0})
	id := player(team, stand, 0, 0)
	c := sv.world.characters[id]
	c.carrying_ore[ore_index_of(team_ore(team))] = 30
	c.carrying_ore[ore_index_of(team_ore(team_third(team, .Alpha == team ? .Beta : .Alpha)))] = 20
	c.carrying_ore[ore_index_of(.Gold)] = 50
	sv.world.characters[id] = c
	yaw, pitch, ok := shoot_aim_at_crusher(character_eye_position(c), team)
	// Right up against it the flat arc hits the front, so do what anyone would
	// and look up at the top of the board.
	if from < 4 { pitch = 0.75 }
	expect(ok, "the hopper can be reached from", from)
	if !ok { return false }
	sv.world.inputs[id] = {yaw = yaw, pitch = pitch, drop = true}
	run(1.5)
	expect(carry_total(sv.world.characters[id].carrying_ore) < 0.5, "G empties the pack")
	sv.world.inputs[id].drop = false
	seen: map[Minion_ID]Minion_Kind; defer delete(seen)
	first_at := f32(-1)
	for k in 0 ..< 60 * 60 {
		server_tick(sv)
		for &m in sv.minions.minions {
			if m.active && !(m.id in seen) {
				seen[m.id] = m.kind
				if first_at < 0 { first_at = f32(k) / 60 }
			}
		}
		busy := sv.rocks.crushers[team_index(team)].slot >= 0
		for &c in sv.chunks.chunks { busy ||= c.active && c.in_hopper }
		if !busy && k > 120 { break }
	}
	run(0.1) // the last body is bought on the tick after the last bite
	for &m in sv.minions.minions { if m.active { seen[m.id] = m.kind } }
	kinds: [Minion_Kind]int
	for _, k in seen { kinds[k] += 1 }
	// A perfect aim can still catch an edge and bounce out. Rarely is fine, and
	// the rock is lying there to be picked up again; the total is checked below.
	shots_missed += sv.chunks.count
	expect(sv.chunks.count <= 1, "every shot goes in, or all but one", sv.chunks.count)
	for &k in sv.chunks.chunks { if k.active { fmt.println("    left lying at", crusher_to_local(team, k.pos), k.radius) } }
	if sv.chunks.count > 0 { return true }
	expect(kinds[.Fodder] == 3 && kinds[.Pusher] == 2 && kinds[.Heavy] == 1,
		"30 of its own, 20 of a rival's and 50 gold make 3 fodder, 2 pushers and a heavy", kinds[.Fodder], kinds[.Pusher], kinds[.Heavy])
	expect(abs(sv.match.essence[team_index(team)] - (50 + 150)) < 0.1, "and all of it counts", sv.match.essence[team_index(team)])
	fmt.printf("  first minion %.1f s after the last rock went in\n", first_at)
	return true
}

// A team with every minion slot taken. Its crusher has to go on working.
@(private = "file")
test_crusher_at_cap :: proc() {
	fmt.println("[Rocks] a crusher whose team is at its minion cap")
	feed :: proc(ore: Ore_Kind, z: f32) { ore_chunk_spawn(&sv.chunks, ore, crusher_to_world(.Alpha, {-0.3, 0, z}), 10, {}) }
	fill :: proc() {
		for k in 0 ..< MAX_MINIONS_PER_TEAM { minion_spawn(&sv.minions, .Fodder, .Alpha, .Alpha, k, 1, 0) }
	}

	// Nobody to fight: they all walk to the golden tower and wait there.
	fresh_server()
	fill()
	run(60)
	n, _ := minion_count_for(&sv.minions, .Alpha)
	expect(n == MAX_MINIONS_PER_TEAM, "sixteen fodder wait at the golden tower", n)
	for k in 0 ..< 5 { feed(.Tide, 2.4 + f32(k) * 0.7) }
	run(35)
	pushers := 0
	for &m in sv.minions.minions { if m.active && m.kind == .Pusher { pushers += 1 } }
	n, _ = minion_count_for(&sv.minions, .Alpha)
	expect(sv.chunks.count == 0 && sv.match.essence[0] > 49.9, "and the rolls still take everything", sv.chunks.count, sv.match.essence[0])
	expect(pushers >= 4 && n <= MAX_MINIONS_PER_TEAM, "each body paid for relieves one of them", pushers, n)

	// All of them busy, and more owed than can be spent: that colour waits, and
	// the rest goes past it.
	fresh_server()
	fill()
	sv.match.wallets[0][ore_index_of(.Tide)] = CRUSHER_OWED_MAX
	feed(.Tide, 1.8)
	feed(.Gold, 2.6)
	for _ in 0 ..< 12 * 60 {
		for &m in sv.minions.minions { m.idle_t = 0 }
		server_tick(sv)
	}
	left := Ore_Kind.None
	for &c in sv.chunks.chunks { if c.active { left = c.ore } }
	expect(sv.chunks.count == 1 && left == .Tide, "gold goes past a colour that has to wait", sv.chunks.count, left)
}

// Every lane, both ways, with nobody in it to fight. A body that stops on the
// way holds one of its team's sixteen places until somebody comes and kills it.
@(private = "file")
test_lanes :: proc() {
	fmt.println("[Rocks] minions walk every lane without getting stuck")
	nobody := new(Entity_World); defer free(nobody)
	nobody^ = entity_world_init()
	for team in TEAMS {
		fresh_server()
		sent, arrived, stuck := 0, 0, 0
		where_: f32
		for t in 0 ..< 12 * 60 * 60 {
			n, _ := minion_count_for(&sv.minions, team)
			if t % 120 == 0 && n < MAX_MINIONS_PER_TEAM {
				k := t / 120
				own := k % 3 == 0
				m := minion_spawn(&sv.minions, own ? .Fodder : .Pusher, team, team_from_index((team_index(team) + k % 3) % 3), k % 15, 1, 0)
				if k % 2 == 0 { m.pos = crusher_chute(team, k) }
				sent += 1
			}
			minions_tick(&sv.minions, nobody, &sv.towers, &sv.chunks, &sv.match, SIMULATION_DT, true)
			for &m in sv.minions.minions {
				if !m.active { continue }
				goal := m.kind == .Fodder ? vec3{} : team_dir(m.lane) * WORLD_LANE_PYLON_FAR_R
				there := len2_vec3(m.pos - goal) < 36
				if there { arrived += 1 } else if m.age > 90 { stuck += 1; where_ = len_vec3(m.pos) }
				if there || m.age > 90 { m.active = false; sv.minions.count -= 1 }
			}
		}
		expect(stuck == 0 && arrived > sent * 9 / 10, team_name(team), "sent", sent, "arrived", arrived, "stuck", stuck, where_)
	}
}

@(private = "file")
shots_missed: int

@(private = "file")
test_playback :: proc() {
	fmt.println("[Rocks] client playback, one packet in five lost")
	fresh_server()
	rocks := new(Client_Rocks); defer free(rocks)
	for i in 0 ..< 12 { ore_chunk_spawn(&sv.chunks, .Verdant, {18 + f32(i % 4), f32(i / 4), 3 + f32(i % 3)}, 8, {3, 1, 2}) }
	track: [600][MAX_ORE_CHUNKS]vec3
	worst_step, worst_err := f32(0), f32(0)
	prev: [MAX_ORE_CHUNKS]vec3
	for t in 0 ..< 600 {
		rock_physics_tick(&sv.rocks, &sv.chunks, &sv.towers, &sv.world, SIMULATION_DT)
		if t == 260 { rock_blast({19, 0, 0.2}, 5, 9) }
		for i in 0 ..< MAX_ORE_CHUNKS { track[t][i] = sv.chunks.chunks[i].pos }
		if t % 2 == 0 && hash_u32(u32(t)) % 5 != 0 {
			pk := rock_build_packet(&sv.rocks, &sv.chunks, u32(t))
			buf: [MAX_PACKET_SIZE]u8
			n := serialize_server_rocks(&pk, buf[:])
			got, _ := deserialize_server_rocks(buf[:n])
			client_rocks_apply(rocks, &got)
		}
		if t < 12 { continue }
		client_rocks_step(rocks, f64(t) - INTERP_DELAY_TICKS)
		for i in 0 ..< MAX_ORE_CHUNKS {
			r := &rocks.slots[i]
			if !r.visible { continue }
			worst_err = max(worst_err, len_vec3(r.pos - track[t - 5][i]))
			if prev[i] != {} { worst_step = max(worst_step, len_vec3(r.pos - prev[i])) }
			prev[i] = r.pos
		}
	}
	shown := 0
	for &r in rocks.slots { if r.visible { shown += 1 } }
	expect(shown == 12, "every rock is drawn", shown)
	expect(worst_err < 0.45, "never far from where it was", worst_err)
	expect(worst_step < 0.55, "and never jumps", worst_step)
	end := f32(0)
	for i in 0 ..< MAX_ORE_CHUNKS { if rocks.slots[i].visible { end = max(end, len_vec3(rocks.slots[i].pos - track[599][i])) } }
	expect(end < 0.02, "and stops where the server stopped it", end)

	ore_chunk_consume(&sv.chunks, 0)
	pk := rock_build_packet(&sv.rocks, &sv.chunks, 602)
	client_rocks_apply(rocks, &pk)
	client_rocks_step(rocks, 603)
	expect(!rocks.slots[0].visible, "a rock that is taken goes away")
	stale := pk; stale.tick_id = 590; stale.present = {0 = 0xFF}
	client_rocks_apply(rocks, &stale)
	client_rocks_step(rocks, 604)
	expect(!rocks.slots[0].visible, "and a late packet does not bring it back")
}

main :: proc() {
	test_wire()
	test_settle()
	test_mining()
	test_vacuum()
	for team in TEAMS {
		for from in ([?]f32{3.0, 4.5, 6.0, 9.0}) {
			fmt.printf("[Rocks] %s's crusher from %.1f m\n", team_name(team), from)
			test_crusher(team, from)
		}
	}
	expect(shots_missed <= 2, "of all those shots at most two bounced out", shots_missed)
	test_crusher_at_cap()
	test_lanes()
	test_playback()
	if failures > 0 {
		fmt.printf("[Rocks] %d FAILED\n", failures)
		panic("rock tests failed")
	}
	fmt.println("[Rocks] all passed")
}
