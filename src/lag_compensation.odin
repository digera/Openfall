package main

import "core:math"

// Lag compensation for beams.
//
// A client draws everyone else a few snapshots in the past, and what it aims
// at takes half a round trip more to reach the server. By then a strafing body
// is a metre or two from where the crosshair was, so a beam traced against the
// present misses a player who was tracking perfectly. Every input therefore
// says which tick its player was looking at, and the beam is traced against
// bodies where they stood then. Walls are not rewound: they do not move.
//
// The price is being hit up to LAG_COMP_MAX_TICKS after reaching cover, which
// is why the rewind is capped and why nothing slower than a beam uses it.

LAG_COMP_MAX_TICKS :: 15  // 250 ms: the drawing delay plus about 120 ms of round trip

// A sample for every tick a rewind can reach, and the one it starts from.
LAG_COMP_SAMPLES :: LAG_COMP_MAX_TICKS + 1

// Later than any tick, so a rewind to it goes nowhere.
LAG_COMP_PRESENT :: f64(max(u32))

Body_Sample :: struct {
	pos:    vec3,
	height: f32, // stance at that tick, not today's
}

// Where one body was on each of its last few ticks. Emptied whenever the body
// gets somewhere without walking there, so no rewind can place it along a line
// it never took, or in the shoes of whoever had its id before.
Body_History :: struct {
	samples: [LAG_COMP_SAMPLES]Body_Sample, // tick t is at t % LAG_COMP_SAMPLES
	newest:  u32,                           // tick of the last sample
	count:   u32,                           // samples in an unbroken run up to it
}

lag_comp_record :: proc(h: ^Body_History, tick: u32, pos: vec3, height: f32) {
	if h.count > 0 && tick != h.newest + 1 {
		h.count = 0
	}
	h.samples[tick % LAG_COMP_SAMPLES] = {pos, height}
	h.newest = tick
	h.count = min(h.count + 1, LAG_COMP_SAMPLES)
}

// Where a body was at `tick`, given where it is now. Between two samples it is
// as low as in either, which is how the client draws a stance change. Asked
// for a time before its history starts, it is where the history starts.
lag_comp_at :: proc(h: ^Body_History, tick: f64, pos: vec3, height: f32) -> (vec3, f32) {
	if h.count == 0 || tick > f64(h.newest) {
		return pos, height
	}
	at := max(tick, f64(h.newest - (h.count - 1)))
	older := u32(at)
	t := f32(at - f64(older))
	a := h.samples[older % LAG_COMP_SAMPLES]
	if t == 0 {
		return a.pos, a.height
	}
	b := h.samples[(older + 1) % LAG_COMP_SAMPLES]
	return lerpv3(a.pos, b.pos, t), min(a.height, b.height)
}

// A tick on the wire: 64ths of a tick, so a body at a dead run is placed to a
// few millimetres, in sixteen bits. That wraps every 17 seconds, and the
// server takes the reading nearest its own clock.
View_Tick :: distinct u16
VIEW_TICK_SCALE :: 64

view_tick_pack :: proc(tick: f64) -> View_Tick {
	return View_Tick(u64(math.round(max(tick, 0) * VIEW_TICK_SCALE)) & 0xFFFF)
}

view_tick_unpack :: proc(wire: View_Tick, now: u32) -> f64 {
	behind := i16(view_tick_pack(f64(now)) - wire)
	return f64(now) - f64(behind) / VIEW_TICK_SCALE
}

// The tick to trace this input's beam at. The client only gets to say how far
// behind it is, within reason, and nobody sees the future.
lag_comp_view :: proc(input: Input_State, now: u32) -> f64 {
	if !input.has_view {
		return LAG_COMP_PRESENT
	}
	return clamp(view_tick_unpack(input.view_tick, now), f64(now) - LAG_COMP_MAX_TICKS, f64(now))
}
