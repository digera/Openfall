package main

// MOVEMENT TUNING. Wall-run, slide, jump and movement-camera settings live here.
// Shared by authoritative movement and prediction; times are
// fixed 60 Hz ticks so rewinding a snapshot cannot change a grace boundary.
WALLRUN :: struct {
	min_speed: f32,             // minimum horizontal entry speed, m/s
	entry_boost: f32,           // additive entry boost; never reduces momentum
	min_tangent: f32,           // minimum fraction of speed parallel to a wall
	approach_dot: f32,          // maximum outward heading component accepted at entry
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
	reverse_dot: f32,           // below this wish cosine: air/slide brake, wall entry/exit reject
	normal_match: f32,          // cosine tolerance for face continuity/lockout
	corner_normal_match: f32,   // same-solid rounded corner continuity; connected lockout cosine
	plane_match: f32,           // tolerance between parallel face planes, metres
	surface_join_tolerance: f32, // gap tolerated when identifying touching solid wall pieces, metres
	curve_lead: f32,            // fraction of observed normal turn anticipated on curved non-box contacts
	curve_step: f32,            // maximum XY sweep length on or approaching ore curvature, metres
	tilt_radians: f32,          // camera bank away from wall, radians
	tilt_rate: f32,             // exponential camera easing rate, 1/s
}{
	min_speed = 4.0, entry_boost = 0.65, min_tangent = 0.30, approach_dot = 0.05,
	probe = 0.14, max_normal_z = 0.15,
	gravity_start = 0.035, gravity_end = 0.22, rise_gravity = 0.65,
	entry_fall = 1.0, max_fall = 3.5,
	max_ticks = 120, lock_ticks = 24, grace_ticks = 7,
	jump_out = 0.58, jump_boost = 0.8, jump_up = 9.5,
	leave_input = 0.65, reverse_dot = -0.25, normal_match = 0.96, plane_match = 0.55,
	corner_normal_match = 0.5,
	surface_join_tolerance = 0.005,
	curve_lead = 0.5,
	curve_step = 0.10,
	tilt_radians = 0.085, tilt_rate = 10.0,
}

SLIDE :: struct {
	min_speed, end_speed: f32, // entry/exit horizontal thresholds, m/s
	entry_boost: f32,         // one additive boost per cooldown, never a speed reset
	drag: f32,                // flat-ground deceleration, m/s squared
	steer_rate: f32,          // heading convergence, 1/s; keeps speed
	brake: f32,               // extra deceleration for reverse input, m/s squared
	max_ticks, cooldown_ticks: u8, // duration and boost cooldown at 60 Hz
	height, eye_height: f32,  // crouched physical hull and eye, metres
	walk_speed: f32,          // crouch speed after the slide ends, m/s
	camera_rate: f32,         // exponential stance camera smoothing, 1/s
}{
	min_speed=6.0, end_speed=3.5, entry_boost=1.2,
	drag=2.0, steer_rate=1.3, brake=10.0,
	max_ticks=90, cooldown_ticks=72,
	height=0.95, eye_height=0.80, walk_speed=2.7, camera_rate=14.0,
}

MOVEMENT_CAMERA :: struct {
	clearance: f32, // eye collision padding and maximum sweep step, metres
	landing_stiffness: f32, // spring restoring acceleration per metre, 1/s squared
	landing_damping: f32, // landing spring velocity damping, 1/s
	landing_min_speed: f32, // downward impact speed needed to kick the view, m/s
	landing_scale: f32, // impact speed to camera spring velocity
	landing_min_kick, landing_max_kick: f32, // spring velocity impulse range, m/s
	strafe_roll_per_speed: f32, // ordinary lateral-movement lean, radians per m/s
	strafe_roll_rate: f32, // easing toward strafe lean or neutral during a wall run, 1/s
	correction_limit: f32, // hard-snap distance and maximum accumulated visual offset, metres
	correction_rate: f32, // exponential decay of the visual correction offset, 1/s
}{clearance=0.05,landing_stiffness=220,landing_damping=16,
	landing_min_speed=2.5,landing_scale=0.035,landing_min_kick=0.05,landing_max_kick=0.30,
	strafe_roll_per_speed=0.006,strafe_roll_rate=8,correction_limit=2.5,correction_rate=16}

JUMP_TIMING :: struct {
	buffer_ticks: u8,      // early press accepted before ground or wall contact, 60 Hz
	ground_grip_ticks: u8, // landing/slide-exit grace before ground friction, 60 Hz
}{buffer_ticks=3,ground_grip_ticks=3}

AIR_JUMP :: struct {
	max_jumps: u8, // extra jumps per airtime; landing and new wall entry recharge them
	up_speed: f32, // minimum upward speed; stronger upward momentum is preserved
}{max_jumps=#config(AIR_JUMP_COUNT,u8(1)),up_speed=CHARACTER_JUMP_VELOCITY}

MOVEMENT_REMOTE :: struct {
	max_extrap_ticks: f64, // maximum velocity-only display prediction during snapshot gaps
	max_corner_ratio: f32, // longest inferred clear corner route / straight distance
	discontinuity_margin: f32, // extra metres beyond physical travel before resetting history
}{max_extrap_ticks=6,max_corner_ratio=2,discontinuity_margin=0.5}

// Invalid tuning must fail the build, rather than divide by zero, produce a
// non-finite jump, or make the eye clearance exceed the checked body hull.
#assert(WALLRUN.max_ticks>0 && WALLRUN.min_speed>0)
#assert(WALLRUN.entry_boost>=0 && WALLRUN.jump_boost>=0 && WALLRUN.jump_up>0)
#assert(WALLRUN.min_tangent>0 && WALLRUN.min_tangent<=1)
#assert(WALLRUN.probe>0 && WALLRUN.max_normal_z>=0 && WALLRUN.max_normal_z<1)
#assert(WALLRUN.approach_dot>= -1 && WALLRUN.approach_dot<=1)
#assert(WALLRUN.leave_input>= -1 && WALLRUN.leave_input<=1)
#assert(WALLRUN.normal_match>0 && WALLRUN.normal_match<1 && WALLRUN.plane_match>0)
#assert(WALLRUN.corner_normal_match>0 && WALLRUN.corner_normal_match<=WALLRUN.normal_match)
#assert(WALLRUN.surface_join_tolerance>=0 && WALLRUN.surface_join_tolerance<WALLRUN.probe)
#assert(WALLRUN.curve_lead>=0 && WALLRUN.curve_lead<=1)
#assert(WALLRUN.curve_step>0 && WALLRUN.curve_step<=CHARACTER_SWEEP_STEP_M)
#assert(WALLRUN.entry_fall>=0 && WALLRUN.tilt_radians>=0 && WALLRUN.tilt_rate>=0)
#assert(WALLRUN.jump_out>=0 && WALLRUN.jump_out<=1)
#assert(WALLRUN.reverse_dot>= -1 && WALLRUN.reverse_dot<=0)
#assert(WALLRUN.gravity_start>=0 && WALLRUN.gravity_end>=WALLRUN.gravity_start)
#assert(WALLRUN.rise_gravity>=0 && WALLRUN.max_fall>0)
#assert(SLIDE.max_ticks>0 && SLIDE.height>0 && SLIDE.height<CHARACTER_HEIGHT_M)
#assert(SLIDE.min_speed>=SLIDE.end_speed && SLIDE.end_speed>0)
#assert(SLIDE.entry_boost>=0 && SLIDE.drag>=0 && SLIDE.brake>=0 && SLIDE.steer_rate>=0)
#assert(SLIDE.walk_speed>=0 && SLIDE.camera_rate>=0)
#assert(SLIDE.eye_height>0 && SLIDE.eye_height<SLIDE.height)
#assert(MOVEMENT_CAMERA.clearance>0 && MOVEMENT_CAMERA.clearance<=CHARACTER_RADIUS_M)
#assert(MOVEMENT_CAMERA.landing_stiffness>0 && MOVEMENT_CAMERA.landing_damping>=0)
#assert(MOVEMENT_CAMERA.landing_min_speed>=0 && MOVEMENT_CAMERA.landing_scale>=0)
#assert(MOVEMENT_CAMERA.landing_min_kick>=0 && MOVEMENT_CAMERA.landing_max_kick>=MOVEMENT_CAMERA.landing_min_kick)
#assert(MOVEMENT_CAMERA.strafe_roll_per_speed>=0 && MOVEMENT_CAMERA.strafe_roll_rate>=0)
#assert(MOVEMENT_CAMERA.correction_limit>0 && MOVEMENT_CAMERA.correction_rate>=0)
#assert(MOVEMENT_REMOTE.max_extrap_ticks>=0)
#assert(MOVEMENT_REMOTE.max_corner_ratio>=1)
#assert(MOVEMENT_REMOTE.discontinuity_margin>=0)
#assert(AIR_JUMP.up_speed>0 && AIR_JUMP.up_speed<=CHARACTER_MAX_RISE)

