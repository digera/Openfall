package main

import "core:math"

// The vacuum: hold F and rocks in front of you come to you. G fires them back
// out. Picking up is a thing you stop and do, and so is putting down.
//
// The server does the pulling (src/server/rock_vacuum.odin), because a rock is
// a physics body and lives there. What is shared is the reach, which the
// client draws, and the rule for when it may run, which decides whether the
// pickaxe is out -- both sides step that.

VACUUM_REACH   :: f32(5.5)    // from the eye
VACUUM_COS     :: f32(0.80)   // about 37 degrees either side of the crosshair
VACUUM_SPEED   :: f32(13.0)   // what a rock comes in at
VACUUM_ACCEL   :: f32(70.0)   // how fast it gets there
VACUUM_GULP_R  :: f32(0.85)   // this close to the mouth and it is in the pack
// A rock at your toes is hard to look straight at, so this near it only has to
// be in front of you.
VACUUM_NEAR_R  :: f32(1.9)
VACUUM_NEAR_COS :: f32(0.25)

SHOOT_SPEED    :: f32(16.0)
SHOOT_INTERVAL :: f32(0.10)   // seconds between rocks while G is held

// Both hands are busy: no vacuum while a spell is winding up or a beam is lit,
// and none while the pack is being emptied, or a rock would come straight back.
vacuum_running :: proc(input: Input_State, channel: Spell_ID, dead: bool) -> bool {
	return input.vacuum && !input.drop && channel == .None && !dead
}

// Vacuuming or shooting, a body has the machine in its hands and not the pick.
pack_in_hand :: proc(input: Input_State) -> bool {
	return input.vacuum || input.drop
}

// Where rocks go in and where they come out: held low in front of the chest,
// so neither one covers the crosshair.
vacuum_mouth :: proc(eye, fwd: vec3) -> vec3 {
	return eye + fwd * 0.55 - vec3{0, 0, 0.32}
}

// Is a rock at `at` something a vacuum at `eye` can pull on? Reach and aim
// only; the server also wants a clear line to it.
vacuum_in_cone :: proc(eye, fwd, at: vec3) -> bool {
	d := at - eye
	l2 := len2_vec3(d)
	if l2 > VACUUM_REACH * VACUUM_REACH {
		return false
	}
	l := math.sqrt(l2)
	if l < 0.05 {
		return true
	}
	need := l < VACUUM_NEAR_R ? VACUUM_NEAR_COS : VACUUM_COS
	return dot_vec3(d, fwd) >= need * l
}

// The pitch that lands a shot `dist` away and `rise` up, by the flatter of the
// two arcs that do. ok is false when nothing reaches.
shoot_pitch_for :: proc(dist, rise: f32) -> (pitch: f32, ok: bool) {
	v2 := SHOOT_SPEED * SHOOT_SPEED
	g := CHUNK_GRAVITY
	disc := v2 * v2 - g * (g * dist * dist + 2 * rise * v2)
	if disc < 0 || dist < 0.1 {
		return 0, false
	}
	return math.atan((v2 - math.sqrt(disc)) / (g * dist)), true
}

// ---------------------------------------------------------------------------
// What a pack looks like. Rocks being carried are not bodies, they are four
// amounts, but everyone should be able to see how loaded somebody is and with
// what. So the pack is drawn as a ball of small rocks held in front of them,
// one for about every ordinary rock's worth.

PACK_ROCKS_MAX :: 12

pack_rock_count :: proc(amount: f32) -> int {
	if amount < 0.5 {
		return 0
	}
	return max(int(math.round(amount / CHUNK_ORE_BASE)), 1)
}

// Slot `i` of the ball, in units of one small rock's radius: one in the middle
// and twelve packed round it.
pack_rock_offset :: proc(i: int) -> vec3 {
	@(static, rodata) OFFSETS := [13]vec3 {
		{0, 0, 0},
		{1, 1, 0}, {-1, -1, 0}, {1, -1, 0}, {-1, 1, 0},
		{1, 0, 1}, {-1, 0, 1}, {0, 1, 1}, {0, -1, 1},
		{1, 0, -1}, {-1, 0, -1}, {0, 1, -1}, {0, -1, -1},
	}
	return OFFSETS[i % 13] * 1.18
}
