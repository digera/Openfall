package main

// The client's rocks: a short history per slot, played back a little behind
// the server so there is always a next sample to move towards.
//
// Nothing here predicts. A rock in a pile is pushed by every other rock in it,
// and a client guessing at that would be wrong in a new way every frame, so it
// draws what happened a twelfth of a second ago, the same as it does with the
// other players.

ROCK_HISTORY     :: 6
// Longer than this between two samples of a rock means it was asleep, not that
// a packet went missing.
ROCK_SLEEP_TICKS :: 6

Client_Rock_Sample :: struct {
	tick: u32,
	pos:  vec3,
	rot:  Rock_Quat,
}

Client_Rock :: struct {
	present: bool,
	gen:     u8,
	ore:     Ore_Kind,
	shape:   u8,
	held:    bool,
	radius:  f32,

	history: [ROCK_HISTORY]Client_Rock_Sample,  // [0] is the newest
	count:   int,

	// The server has let go of it as of this tick. It is drawn until playback
	// gets there, or it would vanish a stride short of the vacuum's mouth.
	gone:      bool,
	gone_tick: u32,

	// What to draw this frame.
	visible: bool,
	pos:     vec3,
	rot:     Rock_Quat,
	speed:   f32,
}

Client_Rocks :: struct {
	slots:       [MAX_ORE_CHUNKS]Client_Rock,
	latest_tick: u32,
	have:        bool,
}

client_rocks_reset :: proc(rocks: ^Client_Rocks) {
	rocks^ = {}
}

client_rocks_apply :: proc(rocks: ^Client_Rocks, packet: ^Server_Rocks_Packet) {
	// UDP can hand us an old packet late. Its positions are in the past and its
	// mask would bring back rocks that are gone.
	if rocks.have && packet.tick_id <= rocks.latest_tick {
		return
	}
	rocks.latest_tick = packet.tick_id
	rocks.have = true

	for i in 0 ..< MAX_ORE_CHUNKS {
		r := &rocks.slots[i]
		here := packet.present[i / 8] & (u8(1) << u8(i % 8)) != 0
		if r.present && !here && !r.gone {
			r.gone = true
			r.gone_tick = packet.tick_id
		}
	}

	for i in 0 ..< int(packet.count) {
		s := &packet.rocks[i]
		r := &rocks.slots[s.slot]
		if !r.present || r.gen != s.gen || r.gone {
			r^ = Client_Rock{present = true, gen = s.gen}
		}
		r.ore = s.ore
		r.shape = s.shape
		r.held = s.held
		r.radius = s.radius
		sample := Client_Rock_Sample{packet.tick_id, s.pos, s.rot}
		// It lay still until just before this. Say so, or playback would slide
		// it slowly from where it slept to here over the whole gap.
		if r.count > 0 && sample.tick - r.history[0].tick > ROCK_SLEEP_TICKS {
			was := r.history[0]
			was.tick = sample.tick - 2
			client_rock_push(r, was)
		}
		client_rock_push(r, sample)
	}
}

@(private = "file")
client_rock_push :: proc(r: ^Client_Rock, s: Client_Rock_Sample) {
	for k := ROCK_HISTORY - 1; k > 0; k -= 1 {
		r.history[k] = r.history[k - 1]
	}
	r.history[0] = s
	r.count = min(r.count + 1, ROCK_HISTORY)
}

// Work out where every rock is at `render_tick`.
client_rocks_step :: proc(rocks: ^Client_Rocks, render_tick: f64) {
	for i in 0 ..< MAX_ORE_CHUNKS {
		r := &rocks.slots[i]
		if !r.present {
			r.visible = false
			continue
		}
		if r.gone && render_tick >= f64(r.gone_tick) {
			r^ = {}
			continue
		}
		oldest := &r.history[r.count - 1]
		if render_tick < f64(oldest.tick) {
			// Not made yet, on this clock.
			r.visible = r.count >= ROCK_HISTORY
			r.pos, r.rot, r.speed = oldest.pos, oldest.rot, 0
			continue
		}
		r.visible = true
		r.pos, r.rot, r.speed = r.history[0].pos, r.history[0].rot, 0
		for k in 0 ..< r.count - 1 {
			a, b := &r.history[k + 1], &r.history[k]
			if render_tick >= f64(b.tick) {
				break
			}
			if render_tick >= f64(a.tick) {
				span := f32(b.tick - a.tick)
				t := f32(render_tick - f64(a.tick)) / max(span, 1)
				r.pos = lerpv3(a.pos, b.pos, t)
				r.rot = rock_quat_lerp(a.rot, b.rot, t)
				r.speed = len_vec3(b.pos - a.pos) / max(span * SIMULATION_DT, 1e-3)
				break
			}
		}
	}
}

// Is there a rock close enough ahead that a vacuum would take hold of it?
client_rock_in_reach :: proc(world: ^Client_World, char: Character_State) -> bool {
	eye := character_eye_position(char)
	fwd := camera_forward(char.yaw, char.pitch)
	for &r in world.rocks.slots {
		if r.visible && !r.held && vacuum_in_cone(eye, fwd, r.pos) {
			return true
		}
	}
	return false
}
