package main

import "core:math"

// WALL RUN TUNING. Shared by authoritative movement and prediction; times are
// fixed 60 Hz ticks so rewinding a snapshot cannot change a grace boundary.
WALLRUN :: struct {
	min_speed: f32,             // minimum horizontal entry speed, m/s
	entry_boost: f32,           // additive entry boost; never reduces momentum
	min_tangent: f32,           // minimum fraction of speed parallel to a wall
	probe: f32,                 // reach beyond the collision hull, metres
	max_normal_z: f32,          // reject floors, ceilings and steeply sloped faces
	gravity_start: f32,         // gravity fraction at entry
	gravity_end: f32,           // gravity fraction at timeout, quadratic ramp
	rise_gravity: f32,          // gravity fraction while rising; prevents floating upward
	entry_fall: f32,            // maximum initial downward speed, m/s
	max_fall: f32,              // terminal downward drift during a run, m/s
	max_ticks: u8,              // maximum continuous time on one wall
	lock_ticks: u8,             // time before the departed face can be regrabbed
	grace_ticks: u8,            // coyote jump after losing contact
	jump_out: f32,              // outward component as fraction of jump XY speed
	jump_boost: f32,            // additive horizontal speed on wall jump, m/s
	jump_up: f32,               // minimum upward launch speed, m/s
	leave_input: f32,           // deliberate wish direction away from the wall
	reverse_dot: f32,           // wish against travel below this cosine detaches
	normal_match: f32,          // cosine tolerance for face continuity/lockout
	plane_match: f32,           // tolerance between parallel face planes, metres
	tilt_radians: f32,          // camera bank away from wall, radians
	tilt_rate: f32,             // exponential camera easing rate, 1/s
}{
	min_speed = 4.0, entry_boost = 0.65, min_tangent = 0.30,
	probe = 0.14, max_normal_z = 0.15,
	gravity_start = 0.035, gravity_end = 0.22, rise_gravity = 0.65,
	entry_fall = 1.0, max_fall = 3.5,
	max_ticks = 120, lock_ticks = 24, grace_ticks = 7,
	jump_out = 0.58, jump_boost = 0.8, jump_up = 9.5,
	leave_input = 0.65, reverse_dot = -0.25, normal_match = 0.96, plane_match = 0.55,
	tilt_radians = 0.085, tilt_rate = 10.0,
}

WALLRUN_COURSE :: #config(WALLRUN_COURSE, false)
WALLRUN_DEBUG :: #config(WALLRUN_DEBUG, WALLRUN_COURSE)

Wallrun_State :: struct {
	active: bool,
	normal: vec3,
	locked_normal: vec3,
	locked_plane: f32,
	ticks, lock_ticks, grace_ticks: u8,
}

wallrun_speed :: proc(v: vec3) -> f32 { return math.sqrt(v.x*v.x + v.y*v.y) }

wallrun_wish :: proc(input: Input_State) -> vec3 {
	return norm_vec3(camera_forward(input.yaw, 0)*input.move_fwd + camera_right(input.yaw)*input.move_str)
}

// Probe the same cylinder samples used for movement. The returned face normal
// comes from collision geometry, not from camera direction or a guessed axis.
wallrun_probe :: proc(pos, dir: vec3, reach: f32) -> (normal: vec3, ok: bool) {
	heights := [2]f32{CHARACTER_HEIGHT_M*0.45, CHARACTER_HEIGHT_M*0.88}
	offsets := [3]f32{0, CHARACTER_RADIUS_M*0.7, -CHARACTER_RADIUS_M*0.7}
	for z in heights {
		for x in offsets {
			from := pos + vec3{x, 0, z}
			to := from + dir*reach
			if world_point_free(from, CHARACTER_RADIUS_M) && !world_point_free(to, CHARACTER_RADIUS_M) {
				n := world_surface_normal(from, to, CHARACTER_RADIUS_M)
				if abs(n.z) <= WALLRUN.max_normal_z {
					return norm_vec3(vec3{n.x, n.y, 0}), true
				}
			}
		}
	}
	return
}

wallrun_leave :: proc(char: ^Character_State, grace: bool) {
	w := &char.wallrun
	if !w.active { return }
	w.active = false
	w.locked_normal = w.normal
	w.locked_plane = dot_vec3(char.pos, w.normal)
	w.lock_ticks = WALLRUN.lock_ticks
	w.grace_ticks = grace ? WALLRUN.grace_ticks : 0
}

wallrun_locked :: proc(char: ^Character_State, n: vec3) -> bool {
	w := &char.wallrun
	return w.lock_ticks > 0 && dot_vec3(n, w.locked_normal) > WALLRUN.normal_match &&
	       abs(dot_vec3(char.pos, n) - w.locked_plane) < WALLRUN.plane_match
}

wallrun_jump :: proc(char: ^Character_State) {
	w := &char.wallrun
	n := w.normal
	pace := wallrun_speed(char.vel)
	tangent := norm_vec3(vec3{char.vel.x, char.vel.y, 0} - n*dot_vec3(char.vel, n))
	if len2_vec3(tangent) < 0.5 { tangent = {-n.y, n.x, 0} }
	pace = min(max(pace, WALLRUN.min_speed) + WALLRUN.jump_boost, CHARACTER_MAX_SPEED)
	dir := tangent*math.sqrt(1-WALLRUN.jump_out*WALLRUN.jump_out) + n*WALLRUN.jump_out
	char.vel = {dir.x*pace, dir.y*pace, max(char.vel.z, WALLRUN.jump_up)}
	wallrun_leave(char, false)
	w.grace_ticks = 0
	char.hop.buffer_ticks = 0
}

wallrun_enter :: proc(char: ^Character_State, input: Input_State, n: vec3) -> bool {
	w := &char.wallrun
	pace := wallrun_speed(char.vel)
	wish := wallrun_wish(input)
	if char.on_ground || char.dead || pace < WALLRUN.min_speed || len2_vec3(wish) < 0.5 ||
	   abs(n.z) > WALLRUN.max_normal_z || wallrun_locked(char,n) { return false }
	heading := vec3{char.vel.x,char.vel.y,0}/pace
	tangent := heading-n*dot_vec3(heading,n)
	if dot_vec3(heading,n) > 0.05 || len_vec3(tangent) < WALLRUN.min_tangent ||
	   dot_vec3(wish,n) > WALLRUN.leave_input { return false }
	w.active=true; w.normal=n; w.ticks=0; w.grace_ticks=0
	tangent=norm_vec3(tangent)*min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED)
	char.vel.x=tangent.x; char.vel.y=tangent.y
	char.vel.z=max(char.vel.z,-WALLRUN.entry_fall)
	return true
}

// Called before ordinary air steering, so entering never loses the incoming
// speed to an axis collision. A jump consumes grace before an opposite grab.
wallrun_tick :: proc(char: ^Character_State, input: Input_State, pressed: bool, dt: f32) {
	w := &char.wallrun
	if char.on_ground || char.dead { w^ = {}; return }
	if w.lock_ticks > 0 { w.lock_ticks -= 1 }
	if pressed && (w.active || w.grace_ticks > 0) { wallrun_jump(char); return }
	if w.grace_ticks > 0 { w.grace_ticks -= 1 }
	wish := wallrun_wish(input)
	if w.active {
		n, contact := wallrun_probe(char.pos, -w.normal, WALLRUN.probe)
		heading := norm_vec3(vec3{char.vel.x,char.vel.y,0})
		if !contact || dot_vec3(n, w.normal) < WALLRUN.normal_match ||
		   w.ticks >= WALLRUN.max_ticks || len2_vec3(wish) < 0.5 ||
		   dot_vec3(wish, w.normal) > WALLRUN.leave_input || dot_vec3(wish,heading) < WALLRUN.reverse_dot {
			wallrun_leave(char, true)
			return
		}
		w.ticks += 1
		w.normal = n // follow shallow face changes; the camera eases separately
		return
	}
	pace := wallrun_speed(char.vel)
	if pace < WALLRUN.min_speed || len2_vec3(wish) < 0.5 { return }
	heading := vec3{char.vel.x, char.vel.y, 0}/pace
	// Include both sides for a grazing entry; the velocity probe catches fast
// approaches before the swept collision has a chance to remove momentum.
	dirs := [3]vec3{heading, camera_right(input.yaw), -camera_right(input.yaw)}
	for dir in dirs {
		n, found := wallrun_probe(char.pos, dir, WALLRUN.probe + pace*dt)
		if !found || wallrun_locked(char, n) || dot_vec3(heading, n) > 0.05 { continue }
		tangent := heading - n*dot_vec3(heading, n)
		if len_vec3(tangent) < WALLRUN.min_tangent || dot_vec3(wish, n) > WALLRUN.leave_input { continue }
		// Only attach within the short contact probe, never magnetize across a gap.
		if _, near := wallrun_probe(char.pos, -n, WALLRUN.probe); !near { continue }
		if wallrun_enter(char,input,n) { return }
	}
}

// Locate a contact using exactly the cylinder samples used by blocked().
// A binary search closes only the free part of a swept substep. Remaining
// travel slides along the actual face, avoiding stair-stepping on rotated boxes.
wallrun_collision_normal :: proc(from, blocked: vec3) -> vec3 {
	for o in CHARACTER_COLLISION_SAMPLES {
		if !world_point_free(blocked+o,CHARACTER_RADIUS_M) {
			return world_surface_normal(from+o,blocked+o,CHARACTER_RADIUS_M)
		}
	}
	return {}
}

wallrun_sweep_xy :: proc(char: ^Character_State, input: Input_State, velocity: vec3, dt: f32) {
	char.vel.x=velocity.x; char.vel.y=velocity.y
	sweeps:=max(int(math.ceil(wallrun_speed(velocity)*dt/CHARACTER_SWEEP_STEP_M)),1)
	for _ in 0..<sweeps {
		remaining:=dt/f32(sweeps)
		for _ in 0..<3 {
			v:=vec3{char.vel.x,char.vel.y,0}
			step:=v*remaining
			if len2_vec3(step)<1e-12 { break }
			end:=char.pos+step
			if !simulate_character_blocked(end) { char.pos=end; break }
			lo: f32=0; hi: f32=1
			for _ in 0..<12 {
				mid:=(lo+hi)*0.5
				if simulate_character_blocked(char.pos+step*mid) { hi=mid } else { lo=mid }
			}
			n:=wallrun_collision_normal(char.pos+step*lo,char.pos+step*hi)
			char.pos+=step*lo
			remaining*=1-lo
			if abs(n.z)>WALLRUN.max_normal_z { char.vel.x=0; char.vel.y=0; break }
			n=norm_vec3(vec3{n.x,n.y,0})
			if char.wallrun.active && dot_vec3(n,char.wallrun.normal)<WALLRUN.normal_match {
				wallrun_leave(char,true)
			}
			if !char.wallrun.active && wallrun_enter(char,input,n) { continue }
			slide:=v-n*min(dot_vec3(v,n),0)
			if char.wallrun.active && len2_vec3(slide)>1e-6 {
				slide=norm_vec3(slide)*wallrun_speed(v)
			}
			char.vel.x=slide.x; char.vel.y=slide.y
		}
	}
}

wallrun_gravity :: proc(w: Wallrun_State) -> f32 {
	t := clampf(f32(w.ticks)/f32(WALLRUN.max_ticks), 0, 1)
	return CHARACTER_GRAVITY*(WALLRUN.gravity_start + (WALLRUN.gravity_end-WALLRUN.gravity_start)*t*t)
}

// External throws interrupt attachment and consume coyote time. Keeping the
// departed-face lock prevents a blast from being swallowed by an instant grab.
wallrun_interrupt :: proc(char: ^Character_State) {
	wallrun_leave(char,false)
	char.wallrun.grace_ticks=0
}

wallrun_roll_target :: proc(w: Wallrun_State, yaw: f32) -> f32 {
	return w.active ? dot_vec3(w.normal, camera_right(yaw))*WALLRUN.tilt_radians : 0
}

wallrun_roll_step :: proc(current: f32, w: Wallrun_State, yaw, dt: f32) -> f32 {
	return current + (wallrun_roll_target(w,yaw)-current)*(1-math.exp(-max(dt,0)*WALLRUN.tilt_rate))
}

// Opt-in course uses the existing box renderer and collision representation.
// South apron: parallel corridor; east: 30-degree wall and short segments;
// north: a right-angle inside corner. Ordinary arena data is untouched.
wallrun_course_init :: proc() {
	for &b in world_floor_boxes { b = {center={0,0,7}, half={120,120,7}} }
	for &b in world_solid_boxes { b = {center={110,110,3}, half={1,1,3}} }
	world_solid_boxes[0] = {center={12,-74,4}, half={18,0.5,4}}
	world_solid_boxes[1] = {center={12,-68,4}, half={18,0.5,4}}
	world_solid_boxes[2] = {center={43,-67,4}, half={12,0.5,4}, yaw=math.PI/6}
	world_solid_boxes[3] = {center={43,-56,4}, half={3,0.5,4}}
	world_solid_boxes[4] = {center={53,-56,4}, half={3,0.5,4}}
	world_solid_boxes[5] = {center={63,-56,4}, half={3,0.5,4}}
	world_solid_boxes[6] = {center={72,-48,4}, half={0.5,8,4}}
	world_solid_boxes[7] = {center={64,-40,4}, half={8,0.5,4}}
}
