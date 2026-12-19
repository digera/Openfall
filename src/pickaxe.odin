package main

import "core:math"

// The pickaxe: how rock comes off a tower.
//
// Spells do not touch towers. Stand within reach of rock your team may mine,
// look at it, and a pick of light comes out of your hand and swings on its
// own cadence. Start winding a spell and it stops; it waits a moment after
// the cast before it starts again. Mining is something you stand still and
// commit to, with your spells down, close enough to be punished for it.
//
// Shared by the server, which deals the damage on the slam, and the client,
// which draws the swing. The stroke clock and the aim are the same code on
// both, so the head lands on the frame the server takes the rock, give or
// take the latency.
//
// The swing's shape (raise, a cubic slam, the settle, the lunge that carries
// the head out to the rock) comes from Yearning's pickaxe.

PICK_PERIOD       :: f32(0.55) // start to start while the rock stays in front of you
PICK_RAISE_END    :: f32(0.40) // fraction of the stroke spent winding back
PICK_SLAM_END     :: f32(0.58) // the head lands here; this is the strike
PICK_REACH_M      :: f32(2.6)  // eye to rock
PICK_DAMAGE       :: f32(28)   // per strike, before tower toughness: two to a lane bump
PICK_CAST_QUIET_S :: f32(0.45) // after a spell the pick waits this long to come back out

#assert(PICK_RAISE_END < PICK_SLAM_END && PICK_SLAM_END < 1)

// One swinging arm. The zero value is a pick at rest.
Pick_State :: struct {
	active: bool, // mid-swing
	stroke: f32,  // 0..1 through the swing while active
	quiet:  f32,  // seconds before a swing may start after casting
}

pick_reset :: proc(p: ^Pick_State) {
	p^ = {}
}

pick_swinging :: proc(p: Pick_State) -> bool {
	return p.active
}

// Advance one arm by `dt`. `ready` is rock in reach under the crosshair,
// `casting` is a spell being wound or held. Returns true on the tick the head
// lands, which is when the caller takes the rock it is aimed at.
//
// A swing that has started finishes even if the rock is lost, so looking away
// mid-stroke whiffs instead of snapping the pick back. A spell does not wait:
// it puts the pick away at once.
pick_step :: proc(p: ^Pick_State, dt: f32, ready, casting: bool) -> (struck: bool) {
	if casting {
		p.active = false
		p.stroke = 0
		p.quiet = PICK_CAST_QUIET_S
		return false
	}
	p.quiet = max(p.quiet - dt, 0)
	if !p.active {
		if !ready || p.quiet > 0 {
			return false
		}
		p.active = true
		p.stroke = 0
	}
	before := p.stroke
	p.stroke += dt / PICK_PERIOD
	if before < PICK_SLAM_END && p.stroke >= PICK_SLAM_END {
		struck = true
	}
	if p.stroke >= 1 {
		if ready {
			p.stroke -= 1
		} else {
			p.active = false
			p.stroke = 0
		}
	}
	return
}

// What a strike from `eye` along `dir` would land on: rock within reach that
// `team` is allowed to mine.
pick_aim :: proc(towers: ^Tower_World, eye, dir: vec3, team: Team_ID) -> (at: vec3, dist: f32, tower: Pylon_ID, node: Node_ID, ok: bool) {
	if towers == nil {
		return
	}
	t, id, node_id, hit := tower_raycast(towers, eye, dir, PICK_REACH_M)
	if !hit {
		return
	}
	tw := tower_get(towers, id)
	if tw == nil || !tower_mineable_by(tw, team) {
		return
	}
	return eye + dir * t, t, id, node_id, true
}

// ---------------------------------------------------------------------------
// The swing, as a pose

// Angles of the handle against the view, through one stroke. Pitch lifts the
// handle above the aim, roll leans it out to the right, twist turns the head
// from across the view to along it. slam_k runs 0 -> 1 through the slam and
// back to 0 on the settle; it is how far the lunge reaches out. A stroke
// below zero is the pick at rest.
pick_angles :: proc(stroke: f32) -> (pitch, roll, twist, slam_k: f32) {
	// Rest: the handle stands up out of the hand, head across, spike toward the work.
	idle_p :: f32(0.96)
	idle_r :: f32(0.44)
	idle_t :: f32(1.22)
	raised_p :: f32(1.28)
	struck_p :: f32(-1.05)
	raised_r :: f32(0.22)
	struck_r :: f32(-0.28)
	raised_t :: f32(0.70)
	struck_t :: f32(0.12)
	if stroke < 0 {
		return idle_p, idle_r, idle_t, 0
	}
	t := clampf(stroke, 0, 1)
	if t < PICK_RAISE_END {
		k := t / PICK_RAISE_END
		k = k * (2 - k)
		return lerpf(idle_p, raised_p, k), lerpf(idle_r, raised_r, k), lerpf(idle_t, raised_t, k), 0
	}
	if t < PICK_SLAM_END {
		k := (t - PICK_RAISE_END) / (PICK_SLAM_END - PICK_RAISE_END)
		k = k * k * k
		return lerpf(raised_p, struck_p, k), lerpf(raised_r, struck_r, k), lerpf(raised_t, struck_t, k), k
	}
	k := (t - PICK_SLAM_END) / (1 - PICK_SLAM_END)
	k = k * k * (3 - 2 * k)
	return lerpf(struck_p, idle_p, k), lerpf(struck_r, idle_r, k), lerpf(struck_t, idle_t, k), 1 - k
}

PICK_HANDLE_M :: f32(0.42)
PICK_HEAD_M   :: f32(0.14) // neck to spike tip
PICK_LUNGE_M  :: f32(0.40) // how far forward the hand holds it at rest

// The pick in a body's hand. `eye` and the basis are the view it swings in,
// `hit_dist` how far away the rock is (the lunge reaches for it at the slam),
// `size` 0..1 how far it has come out of the hand: it grows from the wrist,
// so a pick that is arriving or going is a short one.
//
// Returns the wrist (the hand end of the handle), the neck (where the head
// sits) and the blade direction: the spike points along it from the neck, the
// butt away from it.
pick_pose :: proc(eye, right, up, fwd: vec3, stroke, hit_dist, size: f32) -> (wrist, neck, blade: vec3) {
	pitch, roll, twist, slam_k := pick_angles(stroke)

	cf := math.cos(pitch)
	sf := math.sin(pitch)
	cr := math.cos(roll)
	sr := math.sin(roll)
	handle_dir := norm_vec3(fwd * (cf * cr) + up * sf + right * sr)

	handle_len := PICK_HANDLE_M * size
	base_reach := PICK_LUNGE_M + handle_len + PICK_HEAD_M * size
	want := clampf(hit_dist - 0.06, 0.62, PICK_REACH_M)
	lunge := PICK_LUNGE_M
	if slam_k > 0 {
		lunge = max(PICK_LUNGE_M, lerpf(PICK_LUNGE_M, PICK_LUNGE_M + (want - base_reach), slam_k))
	}

	wrist = eye + right * 0.28 + up * -0.26 + fwd * lunge
	neck = wrist + handle_dir * handle_len

	// Twist 0: spike along the look. Twist pi/2: spike across, toward the work.
	side := cross_vec3(fwd, handle_dir)
	if len2_vec3(side) < 0.04 {
		side = right
	}
	side = norm_vec3(side)
	bit := norm_vec3(cross_vec3(handle_dir, side))
	blade = norm_vec3(bit * math.cos(twist) + side * math.sin(twist))
	if slam_k > 0 {
		strike := norm_vec3(handle_dir * 0.65 + fwd * 0.35)
		blade = norm_vec3(blade * (1 - slam_k * 0.6) + strike * (slam_k * 0.6))
	}
	return
}
