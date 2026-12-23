package main

// Reading packets, handing out seats, and tracing a beam in its caster's past,
// against the real server code. run_net.ps1 / run_net.sh stage this with
// src/*.odin and src/server/*.odin. The packets go over loopback UDP, on ports
// the system picks.

import "core:c"
import "core:fmt"
import "core:math"
import "core:net"
import "core:sys/posix"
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
@(private = "file") sv_addr: Net_Address

@(private = "file")
fresh_server :: proc() {
	if sv != nil {
		network_shutdown(&sv.network)
		rock_physics_shutdown(&sv.rocks)
		free(sv)
	}
	sv = new(Server)
	assert(server_init(sv, 0))
	sv.bots_per_team = 0
	bots_rebalance(sv)
	sv.match.state = .Active
	sv.minions.wave_timer = 1e6 // no free waves in the way
	assert(network_init(&sv.network, 0))
	bound, err := net.bound_endpoint(sv.network.socket)
	assert(err == nil)
	sv_addr = {address = net.IP4_Loopback, port = bound.port}
}

@(private = "file")
fresh_client :: proc() -> (cl: Network_Client) {
	assert(network_init(&cl.endpoint, 0))
	cl.server_addr = sv_addr
	return
}

@(private = "file")
address_of :: proc(cl: ^Network_Client) -> Net_Address {
	bound, _ := net.bound_endpoint(cl.endpoint.socket)
	return {address = net.IP4_Loopback, port = bound.port}
}

// Let the server read what has been sent, then return its answer. Loopback
// delivers at once, but not before send returns on every system.
@(private = "file")
answer :: proc(cl: ^Network_Client) -> (packet: Client_Packet, ok: bool) {
	for _ in 0 ..< 50 {
		server_process_packets(sv)
		if packet, ok = network_client_poll(cl); ok { return }
		time.sleep(time.Millisecond)
	}
	return
}

@(private = "file")
silent :: proc(cl: ^Network_Client) -> bool {
	time.sleep(5 * time.Millisecond)
	server_process_packets(sv)
	time.sleep(5 * time.Millisecond)
	_, ok := network_client_poll(cl)
	return !ok
}

@(private = "file")
seat :: proc(cl: ^Network_Client, team: Team_ID) -> (packet: Client_Packet, ok: bool) {
	network_client_send_hello(cl)
	answer(cl) or_return
	network_client_send_join(cl, team)
	return answer(cl)
}

// core:net sends nothing at all for an empty buffer, so these go by hand.
when ODIN_OS == .Windows {
	foreign import sockets "system:Ws2_32.lib"
	@(default_calling_convention = "c", private = "file")
	foreign sockets {
		sendto :: proc(s: uintptr, buf: rawptr, size: c.int, flags: c.int, to: rawptr, to_size: c.int) -> c.int ---
	}
}

@(private = "file")
send_empty :: proc(from: ^Network_Client, to: Net_Address) {
	at := [16]u8{0 = 2, 2 = u8(to.port >> 8), 3 = u8(to.port), 4 = 127, 7 = 1}
	byte: u8
	when ODIN_OS == .Windows {
		assert(sendto(uintptr(from.endpoint.socket), &byte, 0, 0, &at, size_of(at)) == 0)
	} else {
		assert(posix.sendto(posix.FD(from.endpoint.socket), &byte, 0, {}, (^posix.sockaddr)(&at), size_of(at)) == 0)
	}
}

@(private = "file")
send_input :: proc(cl: ^Network_Client, tick: u32) {
	packet := Client_Input_Packet{newest_tick = tick, count = 1}
	network_client_send_input(cl, &packet)
}

@(private = "file")
test_receive :: proc() {
	fmt.println("[Net] receiving")
	fresh_server()
	player, stranger := fresh_client(), fresh_client()
	joined, ok := seat(&player, .Alpha)
	expect(ok && joined.kind == .Server_Welcome, "a client joins", joined.kind)

	for _ in 0 ..< 100 { send_empty(&stranger, sv_addr) }
	send_input(&player, 1)
	time.sleep(20 * time.Millisecond)
	server_process_packets(sv)
	expect(sv.clients[0].input_count == 1, "100 empty datagrams do not hold up the input behind them", sv.clients[0].input_count)

	// Windows answers a datagram to a port nobody has by failing a later read.
	for _ in 0 ..< 20 {
		gone := fresh_client()
		network_client_send_hello(&gone)
		network_client_shutdown(&gone)
	}
	time.sleep(20 * time.Millisecond)
	server_process_packets(sv)
	send_input(&player, 2)
	time.sleep(20 * time.Millisecond)
	server_process_packets(sv)
	expect(sv.clients[0].input_count == 2, "nor do replies to clients that have gone", sv.clients[0].input_count)

	big: [MAX_PACKET_SIZE + 200]u8
	network_send(&stranger.endpoint, big[:], len(big), sv_addr)
	send_input(&player, 3)
	time.sleep(20 * time.Millisecond)
	server_process_packets(sv)
	expect(sv.clients[0].input_count == 3, "nor does a datagram too big to read", sv.clients[0].input_count)

	// The same from the client's side, with someone else posing as the server.
	for (network_client_poll(&player) or_else {}).kind != .Invalid {}
	fake := Server_Welcome_Packet{your_entity_id = 9, team = .Gamma}
	buf: [64]u8
	at := address_of(&player)
	network_send(&stranger.endpoint, buf[:], serialize_server_welcome(&fake, buf[:]), at)
	send_empty(&stranger, at)
	buf = 0xFF
	network_send(&sv.network, buf[:], 40, at)
	server_send_lobby(sv, at, .None)
	time.sleep(20 * time.Millisecond)
	got, got_ok := network_client_poll(&player)
	expect(got_ok && got.kind == .Server_Lobby, "a client steps over a stranger's packet and a bad one to the server's", got.kind)
}

@(private = "file")
test_join_token :: proc() {
	fmt.println("[Net] join token")
	fresh_server()
	cl, other := fresh_client(), fresh_client()

	network_client_send_join(&cl, .Alpha)
	got, ok := answer(&cl)
	expect(ok && got.kind == .Server_Lobby && got.lobby.reject == .None && sv.client_count == 0, "without a token a Join gets a lobby and no seat")
	good := cl.join_token
	expect(good == server_join_token(sv, address_of(&cl)), "and the lobby has the right one")

	cl.join_token = good + 1
	network_client_send_join(&cl, .Alpha)
	got, ok = answer(&cl)
	expect(ok && got.kind == .Server_Lobby && sv.client_count == 0, "so does a wrong token")

	other.join_token = good
	network_client_send_join(&other, .Alpha)
	got, ok = answer(&other)
	expect(ok && got.kind == .Server_Lobby && sv.client_count == 0, "and one that was given to somebody else")

	// Each period the server's clock moves is one more the token has aged.
	age :: proc() { sv.start_time._nsec -= i64(JOIN_TOKEN_PERIOD) }
	age()
	expect(server_join_token_ok(sv, address_of(&cl), good), "a token outlives the period it was made in")
	age()
	expect(!server_join_token_ok(sv, address_of(&cl), good), "but not the next")
	cl.join_token = good
	network_client_send_join(&cl, .Beta)
	got, ok = answer(&cl)
	expect(ok && got.kind == .Server_Lobby && got.lobby.reject == .None && cl.join_token != good, "an old one is answered with a fresh one")
	network_client_send_join(&cl, .Beta)
	got, ok = answer(&cl)
	expect(ok && got.kind == .Server_Welcome && got.welcome.team == .Beta && sv.client_count == 1, "which seats them")

	for (network_client_poll(&cl) or_else {}).kind != .Invalid {}
	cl.join_token = 0
	network_client_send_join(&cl, .Gamma)
	got, ok = answer(&cl)
	expect(ok && got.kind == .Server_Welcome && got.welcome.team == .Gamma, "a seated client switches team without one")

	quiet := sv.clients[0].last_packet
	time.sleep(2 * time.Millisecond)
	network_client_send_hello(&cl)
	got, ok = answer(&cl)
	expect(ok && got.kind == .Server_Welcome && sv.clients[0].last_packet == quiet, "a Hello is answered but does not keep a seat alive")
}

@(private = "file")
test_bad_packets :: proc() {
	fmt.println("[Net] packets that must be refused")
	fresh_server()
	cl := fresh_client()
	buf: [64]u8

	buf[0], buf[1] = PROTOCOL_VERSION, u8(Packet_Type.Client_Hello)
	network_send(&cl.endpoint, buf[:], 2, sv_addr)
	expect(silent(&cl), "a Hello shorter than the lobby it asks for")
	size := serialize_client_hello(buf[:])
	lobby := Server_Lobby_Packet{}
	reply: [64]u8
	expect(size >= serialize_server_lobby(&lobby, reply[:]), "a real Hello is no shorter", size)
	join := Client_Join_Packet{team = .Alpha}
	expect(serialize_client_join(&join, buf[:]) >= SERVER_LOBBY_BYTES, "nor is a Join with no name")

	// Version 28's Join, under this version's number: team, then name.
	buf = {}
	buf[0], buf[1], buf[2] = PROTOCOL_VERSION, u8(Packet_Type.Client_Join), 1
	network_send(&cl.endpoint, buf[:], 4, sv_addr)
	expect(silent(&cl) && sv.client_count == 0, "a Join of the old size")
	serialize_client_hello(buf[:])
	buf[0] = PROTOCOL_VERSION - 1
	network_send(&cl.endpoint, buf[:], size, sv_addr)
	expect(silent(&cl), "the previous protocol version")

	seat(&cl, .Alpha)
	packet := Client_Input_Packet{newest_tick = 9, count = INPUT_REDUNDANCY}
	packet.inputs[0] = {has_view = true, view_tick = 0xABCD}
	size = serialize_client_input(&packet, buf[:])
	back, ok := deserialize_client_input(buf[:size])
	expect(ok && back.inputs[0].view_tick == 0xABCD && back.inputs[0].has_view && !back.inputs[1].has_view, "an input carries its view tick", size)
	network_send(&cl.endpoint, buf[:], size - 2 * INPUT_REDUNDANCY, sv_addr)
	silent(&cl)
	expect(sv.clients[0].input_count == 0, "an input of the old size")
	seed := u32(7)
	for _ in 0 ..< 300 {
		for &b in buf { seed = hash_u32(seed + 1); b = u8(seed) }
		buf[0] = PROTOCOL_VERSION
		network_send(&cl.endpoint, buf[:], int(seed % 64) + 1, sv_addr)
	}
	silent(&cl)
	expect(sv.running && sv.client_count <= 1, "300 packets of noise do no harm")
}

@(private = "file")
test_seats :: proc() {
	fmt.println("[Net] seats")
	fresh_server()
	home := Net_Address{address = net.IP4_Address{203, 0, 113, 9}, port = 1000}
	for i in 0 ..< MAX_SEATS_PER_ADDRESS {
		expect(!server_address_full(sv, home), "there is room for one more from an address", i + 1)
		home.port += 1
		server_register_client(sv, home, team_from_index(i % TEAM_COUNT), {})
	}
	home.port += 1
	expect(server_validate_join(sv, home, .Spectator) == .Address_Full, "and then there is not")
	expect(server_validate_join(sv, home, .Spectator, true) == .None, "though someone already in may still move")
	expect(server_validate_join(sv, {address = net.IP4_Address{203, 0, 113, 10}, port = 1000}, .Spectator) == .None, "its neighbour is not affected")

	fresh_server()
	local: [MAX_SEATS_PER_ADDRESS + 2]Network_Client
	for &cl, i in local {
		cl = fresh_client()
		seat(&cl, team_from_index(i % TEAM_COUNT))
	}
	expect(sv.client_count == len(local), "this machine has no such limit", sv.client_count)

	fresh_server()
	watchers: [MAX_SPECTATORS]Network_Client
	for &cl in watchers { cl = fresh_client(); seat(&cl, .Spectator) }
	expect(server_spectator_count(sv) == MAX_SPECTATORS, "spectators fill their places")
	late := fresh_client()
	got, ok := seat(&late, .Spectator)
	expect(ok && got.kind == .Server_Lobby && got.lobby.reject == .Spectators_Full, "the next one is told why not", got.lobby.reject)
	got, ok = seat(&late, .Alpha)
	expect(ok && got.kind == .Server_Welcome, "but may play")
	for (network_client_poll(&late) or_else {}).kind != .Invalid {}
	network_client_send_join(&late, .Spectator)
	got, ok = answer(&late)
	expect(ok && got.kind == .Server_Lobby && got.lobby.reject == .Spectators_Full && sv.clients[MAX_SPECTATORS].team == .Alpha, "and keeps that seat on asking to watch from it")
}

// ---------------------------------------------------------------------------
// Beams

// Nothing but floor, so only the bodies decide what a beam meets.
@(private = "file")
open_ground :: proc() {
	g_towers = nil
	for &b in world_floor_boxes { b = {center = {0, 0, 10}, half = {200, 200, 10}} }
	for &b in world_solid_boxes { b = {center = {190, 190, 5}, half = {1, 1, 5}} }
}

@(private = "file")
trace :: proc(world: ^Entity_World, from: Entity_ID, at: vec3, view: f64) -> (beam: Beam_State) {
	eye := character_eye_position(world.characters[from])
	beam_trace(world, from, &SPELL_DEFS[.Thunderbolt], eye, norm_vec3(at + {0, 0, 0.9} - eye), 1, view, &beam)
	return
}

@(private = "file")
test_rewind :: proc() {
	fmt.println("[Beam] rewinding")
	fresh_server()
	open_ground()
	world := &sv.world
	now := u32(100)
	me := entity_spawn(world, {}, .Alpha)
	foe := entity_spawn(world, {}, .Beta)
	// Six metres a second across the crosshair, ten metres out.
	path :: proc(tick: f64) -> vec3 { return {10, f32(tick - 100) * 0.1, 0} }
	for t in now - 40 ..< now { lag_comp_record(&world.histories[foe], t, path(f64(t)), CHARACTER_HEIGHT_M) }
	world.characters[foe].pos = path(f64(now))

	expect(trace(world, me, path(90.5), LAG_COMP_PRESENT).hit == INVALID_ENTITY, "aimed at the past, a beam in the present misses")
	beam := trace(world, me, path(90.5), 90.5)
	expect(beam.hit == foe, "and hits when it is traced in that past")
	expect(len_vec3(beam.end - path(100)) < 1.2, "others are shown it ending on the body where it is now", beam.end)
	expect(trace(world, me, path(100), 90.5).hit == INVALID_ENTITY, "aimed at the present, it does not")
	last, _ := lag_comp_at(&world.histories[foe], f64(now - 1), path(f64(now)), 0)
	expect(last == path(f64(now - 1)), "the newest tick on record is that tick and not the present", last)

	input :: proc(tick: f64) -> Input_State { return {has_view = true, view_tick = view_tick_pack(tick)} }
	expect(abs(lag_comp_view(input(90.5), now) - 90.5) < 0.01, "an input's view tick survives the wire")
	expect(abs(lag_comp_view(input(65530.25), 65541) - 65530.25) < 0.01, "and its sixteen bits running over")
	expect(lag_comp_view(input(60), now) == f64(now - LAG_COMP_MAX_TICKS), "it may not claim more than the limit")
	expect(trace(world, me, path(60), lag_comp_view(input(60), now)).hit == INVALID_ENTITY, "so a body aimed at from further back is missed")
	expect(lag_comp_view(input(140), now) == f64(now), "nor the future")
	expect(lag_comp_view({}, now) == LAG_COMP_PRESENT, "a bot's input means the present")

	// Stance.
	for t in now - 16 ..< now { lag_comp_record(&world.histories[foe], t, {10, 0, 0}, t < 95 ? CHARACTER_HEIGHT_M : SLIDE.height) }
	world.characters[foe].pos = {10, 0, 0}
	world.characters[foe].slide.crouched = true
	head := vec3{10, 0, CHARACTER_HEIGHT_M - 0.9 - 0.1}
	expect(trace(world, me, head, 92).hit == foe && trace(world, me, head, 97).hit == INVALID_ENTITY, "a body is as tall as it was then")

	// Someone in between who has since stepped aside was still in the way.
	mate := entity_spawn(world, {5, 4, 0}, .Gamma)
	for t in now - 16 ..< now { lag_comp_record(&world.histories[mate], t, {5, 0, 0}, CHARACTER_HEIGHT_M) }
	expect(trace(world, me, {10, 0, 0}, 92).hit == mate, "the nearest body is the nearest one then")
}

@(private = "file")
test_teleports :: proc() {
	fmt.println("[Beam] a body that did not walk there")
	fresh_server()
	open_ground()
	world := &sv.world
	me := entity_spawn(world, {}, .Alpha)
	foe := entity_spawn(world, {10, -4, 0}, .Beta, math.PI / 2)
	for _ in 0 ..< 20 { server_tick(sv) }
	expect(world.histories[foe].count == LAG_COMP_SAMPLES, "the server keeps a history of everyone")
	from := world.characters[foe].pos
	expect(trace(world, me, from, f64(sv.tick_id - 10)).hit == foe, "standing still they are hit in the past")

	// Anywhere along the jump, at any tick the server would allow.
	anywhere :: proc(world: ^Entity_World, me, foe: Entity_ID, from, to: vec3) -> (hits: int) {
		for step in 0 ..= 16 {
			at := lerpv3(from, to, f32(step) / 16)
			if len_vec3(at - to) < 0.8 { continue }
			for back in 0 ..= LAG_COMP_MAX_TICKS {
				if trace(world, me, at, f64(sv.tick_id) - f64(back) - 0.5).hit == foe { hits += 1 }
			}
		}
		return
	}
	expect(server_handle_spell_cast(sv, foe, .Blink, 1, sv.tick_id), "they Blink")
	server_tick(sv); server_tick(sv)
	to := world.characters[foe].pos
	expect(len_vec3(to - from) > 3, "some way", len_vec3(to - from))
	expect(anywhere(world, me, foe, from, to) == 0, "and no beam finds them where they were or in between")
	expect(trace(world, me, to, f64(sv.tick_id - 10)).hit == foe, "only where they are")

	entity_destroy(world, foe)
	next := entity_spawn(world, {10, 5, 0}, .Beta)
	server_tick(sv); server_tick(sv)
	expect(next == foe && anywhere(world, me, next, to, {10, 5, 0}) == 0, "whoever gets a used id does not get its past")

	world.characters[next].health = 0
	for _ in 0 ..< int(RESPAWN_DELAY_SEC * 60) + 2 { server_tick(sv) }
	expect(entity_alive(world, next) && world.histories[next].count < 5, "nor does a respawned body keep its own", world.histories[next].count)
	for _ in 0 ..< 20 { server_tick(sv) }
	server_round_reset(sv)
	expect(world.histories[next].count == 0 && world.histories[me].count == 0, "nor anyone after a round reset")
}

@(private = "file")
test_minions_and_arcs :: proc() {
	fmt.println("[Beam] minions and arcs")
	fresh_server()
	open_ground()
	world := &sv.world
	now := u32(100)
	me := entity_spawn(world, {}, .Alpha)
	m := minion_spawn(&sv.minions, .Fodder, .Beta, .Beta, 0, 1, 1)
	for t in now - 16 ..< now { lag_comp_record(&m.history, t, {8, f32(int(t) - 100) * 0.1, 0}, MINION_HEIGHT_M) }
	m.pos = {8, 0, 0}
	at := vec3{8, -1, -0.4}
	expect(!trace(world, me, at, LAG_COMP_PRESENT).hit_minion && trace(world, me, at, 90).hit_minion, "a minion is met where it was")
	m^ = {}

	foe := entity_spawn(world, {10, 0, 0}, .Beta)
	near := entity_spawn(world, {12, 3, 0}, .Beta)
	for t in now - 16 ..< now {
		lag_comp_record(&world.histories[foe], t, {10, 0, 0}, CHARACTER_HEIGHT_M)
		lag_comp_record(&world.histories[near], t, {12, 3, 0}, CHARACTER_HEIGHT_M)
	}
	beam := trace(world, me, {10, 0, 0}, 90)
	expect(beam.hit == foe && beam.chain_count == 1 && beam.chains[0] == near, "an arc finds the body next to it")
	world.characters[near].pos = {12, 9, 0}
	expect(trace(world, me, {10, 0, 0}, 90).chain_count == 0, "but not one that has since got out of its reach")
	world.characters[near].pos = {13, 3, 0}
	expect(trace(world, me, {10, 0, 0}, 90).chain_count == 1, "one still in reach is fair game")
	world_solid_boxes[0] = {center = {13.1, 2, 2}, half = {1.2, 0.4, 2}} // in the way now, not then
	expect(trace(world, me, {10, 0, 0}, 90).chain_count == 0, "unless it is behind a wall by now")
	world_solid_boxes[0] = {center = {5, 2, 2}, half = {0.2, 1.5, 2}}
	world.characters[foe].pos = {10, 4, 0}
	beam = trace(world, me, {10, 0, 0}, 90)
	expect(beam.hit == foe && len_vec3(beam.end - vec3{10, 0, 0.9}) < 0.5, "and nobody is shown the beam going through one", beam.end)
}

// The whole way round: a client's packets into the queue, the tick, the beam.
@(private = "file")
test_beam_over_the_wire :: proc() {
	fmt.println("[Beam] from a client's input")
	fresh_server()
	cl := fresh_client()
	joined, _ := seat(&cl, .Alpha)
	me := joined.welcome.your_entity_id
	open_ground()
	world := &sv.world
	world.characters[me].pos = {}
	foe := entity_spawn(world, {10, 0, 0}, .Beta)
	track: [400]vec3
	hits, lit := [2]int{}, [2]int{}
	for t in 1 ..< u32(400) {
		seen := max(int(sv.tick_id) - 11, 0) // what 60 ms of round trip leaves on the screen
		eye := character_eye_position(world.characters[me])
		aim := track[seen] + {0, 0, 0.9} - eye
		input := Input_State{charge_spell = .Thunderbolt, yaw = math.atan2(aim.y, aim.x), pitch = math.asin(aim.z / len_vec3(aim))}
		rewound := t >= 200
		input.view_tick, input.has_view = view_tick_pack(f64(seen)), rewound
		packet := Client_Input_Packet{newest_tick = t, count = 1}
		packet.inputs[0] = input
		network_client_send_input(&cl, &packet)
		world.inputs[foe] = {move_str = (t / 40) % 2 == 0 ? 1 : -1}
		world.characters[foe].health, world.characters[me].mana = HEALTH_MAX, MANA_MAX
		server_tick(sv)
		track[sv.tick_id - 1] = world.characters[foe].pos
		k := rewound ? 1 : 0
		if t % 200 > 30 && spell_state_beaming(&world.spell_states[me]) {
			lit[k] += 1
			if world.spell_states[me].beam.hit == foe { hits[k] += 1 }
		}
	}
	expect(lit[0] > 100 && f32(hits[0]) / f32(lit[0]) < 0.4, "tracked without a view tick a strafing body is mostly missed", hits[0], "of", lit[0])
	expect(lit[1] > 100 && f32(hits[1]) / f32(lit[1]) > 0.95, "and with one it is hit", hits[1], "of", lit[1])
}

main :: proc() {
	test_receive()
	test_join_token()
	test_bad_packets()
	test_seats()
	test_rewind()
	test_teleports()
	test_minions_and_arcs()
	test_beam_over_the_wire()
	if failures > 0 {
		fmt.printf("[Net] %d FAILED\n", failures)
		panic("net tests failed")
	}
	fmt.println("[Net] all passed")
}
