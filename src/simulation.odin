package main

import "core:math"

// Shared deterministic character simulation.
// Used by both client (prediction) and server (authoritative).
// Determinism requirements:
// - Fixed timestep (60Hz)
// - f32 math only, identical code paths on both ends
// - Same collision rules (world_map.odin)

SIMULATION_TICK_RATE :: 60
SIMULATION_DT :: f32(1.0 / SIMULATION_TICK_RATE)

CHARACTER_HEIGHT_M     :: 1.72
CHARACTER_EYE_HEIGHT_M :: 1.56
CHARACTER_RADIUS_M     :: 0.22

CHARACTER_WALK_SPEED   :: f32(5.4)
CHARACTER_SPRINT_MULT  :: f32(1.45)
CHARACTER_SLOW_MULT    :: f32(0.55)
CHARACTER_GROUND_ACCEL :: f32(14.0)   // exponential approach rate (1/s)
CHARACTER_AIR_ACCEL    :: f32(2.2)
CHARACTER_GRAVITY      :: f32(22.0)
CHARACTER_JUMP_VELOCITY :: f32(6.6)

// Momentum. Nothing here makes anyone faster: speed comes from a Gust pad, an
// orb blast or a knockback, and these rules decide how much of it survives.
//
// In the air, above run speed, steering bends the heading without bleeding the
// pace; pulling back against it still brakes. Below run speed the air behaves
// as it always did.
//
// Bunny hopping is not a rule; it falls out of when the feet grip. Touchdown
// makes a body grounded at once -- it can jump, and the landing is charged --
// but friction only takes hold after HOP_SETTLE_TICKS of contact. A jump in
// that gap leaves before friction has run once, so the whole speed carries.
// A jump after it has already lost whatever those ticks of grip took: a little
// late costs a little, a lot late costs most of it.
//
// Jumping takes a press, not a held key, so holding Space jumps once and then
// lands and grips like anyone else. After the air-jump budget is spent, a
// press up to HOP_GRACE_TICKS before touchdown is held over and fires the
// moment the feet arrive, so an early press is not a lost one.
//
// Every landing faster than HOP_SAFE_SPEED costs health (landing_damage), so a
// chain of hops is health traded for ground covered.
HOP_SETTLE_TICKS  :: JUMP_TIMING.ground_grip_ticks
HOP_GRACE_TICKS   :: JUMP_TIMING.buffer_ticks
CHARACTER_AIR_TURN :: f32(2.5) // 1/s: how fast air steering bends momentum above run speed
CHARACTER_MAX_SPEED :: f32(30.0)  // horizontal, m/s
CHARACTER_MAX_RISE  :: f32(20.0)  // upward, m/s: the most any blast can throw a body skyward

// Collision is swept in steps no longer than this, so a body flying at the
// speed cap still stops against a crate rather than half a tick short of it.
CHARACTER_SWEEP_STEP_M :: f32(0.3)

// How far under the feet to look for something to stand on. A body resting on
// a crate or a tower that walks off the edge starts to fall.
CHARACTER_GROUND_PROBE_M :: f32(0.05)

// Landing damage. A normal jump lands at about 6 m/s and a walk off a crate top
// at about 10; neither hurts. Coming down harder than FALL_SAFE_SPEED -- a rocket jump,
// a blast off a pillar -- does. Running into the ground faster than a sprint
// hurts too, which is what makes a long hop chain cost something.
FALL_SAFE_SPEED     :: f32(11.0)  // m/s downward: a drop of about 2.75 m is free
FALL_DAMAGE_PER_MPS :: f32(6.0)   // health per m/s past it
HOP_SAFE_SPEED      :: f32(8.0)   // m/s horizontal: sprint pace lands free
HOP_DAMAGE_PER_MPS  :: f32(1.2)   // health per m/s past it

// Jump timing and spent air jumps are replayed from the owner's snapshot.
Hop_State :: struct {
	jump_held:    bool, // jump was down last tick, so a press is the edge
	buffer_ticks: u8,   // counts down from HOP_GRACE_TICKS + 1 after a press
	ground_ticks: u8,   // ticks since touchdown, saturating; 0 while airborne
	air_jumps_used: u8, // reset on landing or a new wall run; holding jump cannot spend it
}

HOP_GROUND_TICKS_MAX :: 15

#assert(HOP_GRACE_TICKS + 1 <= 7)               // buffer_ticks has three bits on the wire
#assert(HOP_SETTLE_TICKS < HOP_GROUND_TICKS_MAX) // ground_ticks has four

// What the feet hit the ground with on the tick they touched down.
Landing :: struct {
	fall_speed: f32, // m/s downward
	run_speed:  f32, // m/s horizontal
}

// Health a landing costs. Zero for anything a normal jump or a sprint does.
landing_damage :: proc(landing: Landing) -> f32 {
	fall := max(landing.fall_speed - FALL_SAFE_SPEED, 0) * FALL_DAMAGE_PER_MPS
	run := max(landing.run_speed - HOP_SAFE_SPEED, 0) * HOP_DAMAGE_PER_MPS
	return fall + run
}

STAMINA_SPRINT_DRAIN   :: f32(24.0)   // per second while sprinting
STAMINA_SPRINT_MIN     :: f32(40.0)   // empty bar must climb back to here before sprint will start

// Aim lock burns the bar faster than a sprint, so tracking is bought with the
// legs: about ten and a half seconds of help on a full bar, and none of it
// spent running. The client asks for the lock and the server charges for it,
// so the cost cannot be dodged by a client that stops sending the flag; that
// also stops the assist it is asking for.
STAMINA_AIM_LOCK_DRAIN :: f32(28.0)   // per second while locked onto a target
STAMINA_AIM_LOCK_MIN   :: f32(20.0)   // need this much before a lock will engage

// Simulate one character for one tick.
simulate_character_step :: proc(char: ^Character_State, input: Input_State, dt: f32) {
	// Look is absolute; wrap/clamp defensively.
	char.yaw = wrap_angle(input.yaw)
	char.pitch = clampf(input.pitch, -CAM_PITCH_MAX, CAM_PITCH_MAX)

	if char.slow_ticks > 0 {
		char.slow_ticks -= 1
	}
	char.landing = {}

	// A press is the edge, not the held key. Contacts resolve before air jumps;
	// an unspent press can wait for ground/wall contact for HOP_GRACE_TICKS.
	pressed := input.jump && !char.hop.jump_held
	char.hop.jump_held = input.jump
	if pressed {
		char.hop.buffer_ticks = HOP_GRACE_TICKS + 1
	} else if char.hop.buffer_ticks > 0 {
		char.hop.buffer_ticks -= 1
	}

	if char.dead {
		char.wallrun = {}
		char.slide = {}
		char.vel = {}
		char.sprint_active = false
		char.hop.buffer_ticks = 0
		char.hop.ground_ticks = 0
		char.hop.air_jumps_used = 0
		return
	}

	character_ease_out_of_rock(char)
	if char.on_ground { char.hop.air_jumps_used=0 }
	slide_tick(char,input)
	wallrun_tick(char, input, pressed, dt)
	simulate_character_move_xy(char, input, dt)
	simulate_character_move_z(char, input, dt)
	// Resolve ground/wall contact first. Those jumps consume the press buffer,
	// so one press cannot launch twice. With no contact, a fresh press spends
	// an air jump immediately; an exhausted budget keeps normal buffering.
	character_air_jump(char,pressed)
	slide_stance(char,input)
}

character_air_jump :: proc(char:^Character_State, pressed:bool) {
	if !pressed || char.dead || char.on_ground || char.wallrun.active ||
	   char.hop.buffer_ticks==0 || char.hop.air_jumps_used>=AIR_JUMP.max_jumps { return }
	char.vel.z=max(char.vel.z,AIR_JUMP.up_speed)
	char.hop.air_jumps_used+=1
	char.hop.buffer_ticks=0
	char.hop.ground_ticks=0
}

@(private)
simulate_character_move_xy :: proc(char: ^Character_State, input: Input_State, dt: f32) {
	wish_fwd := input.move_fwd
	wish_str := input.move_str
	wish_len := math.sqrt(wish_fwd * wish_fwd + wish_str * wish_str)
	moving := wish_len > 0.001

	// Aim lock and sprint draw on the same bar and cannot be held together:
	// tracking costs you the ability to close or break away while it runs.
	aim_locking := input.aim_lock && char.stamina > 0
	// A sprint already running may drain the bar to empty. Starting one takes
	// a real reserve: one tick of regen at 0 is enough to satisfy `> 0`, and
	// holding Shift would otherwise sprint forever on an empty bar.
	wants_sprint := input.sprint && moving && char.on_ground && !aim_locking && !char.slide.crouched
	sprinting := false
	if wants_sprint {
		if char.sprint_active {
			sprinting = char.stamina > 0
		} else {
			sprinting = char.stamina >= STAMINA_SPRINT_MIN
		}
	}
	char.sprint_active = sprinting

	if aim_locking {
		char.stamina = max(char.stamina - STAMINA_AIM_LOCK_DRAIN * dt, 0)
	} else if sprinting {
		char.stamina = max(char.stamina - STAMINA_SPRINT_DRAIN * dt, 0)
	} else {
		char.stamina = min(char.stamina + STAMINA_REGEN_PER_SEC * dt, STAMINA_MAX)
	}

	speed := CHARACTER_WALK_SPEED
	if char.slide.crouched { speed = SLIDE.walk_speed }
	if sprinting {
		speed *= CHARACTER_SPRINT_MULT
	}
	speed *= carry_speed_mult(char.carrying_ore)
	if char.slow_ticks > 0 {
		speed *= CHARACTER_SLOW_MULT
	}

	wish := vec3{}
	if moving {
		if wish_len > 1 {
			wish_fwd /= wish_len
			wish_str /= wish_len
		}
		look := camera_forward(char.yaw, 0)
		right := camera_right(char.yaw)
		wish = {
			(look.x * wish_fwd + right.x * wish_str) * speed,
			(look.y * wish_fwd + right.y * wish_str) * speed,
			0,
		}
	}

	// Exponential approach toward the wish velocity. On the ground this gives
	// crisp starts and stops; in the air it gives limited steering while
	// preserving momentum.
	vel_xy := vec3{char.vel.x, char.vel.y, 0}
	pace := len_vec3(vel_xy)
	if char.slide.active {
		vel_xy = slide_velocity(char,input,dt)
	} else if char.on_ground {
		// The feet only grip once they have settled. Until then the body
		// slides on whatever it landed with, and that gap is the hop.
		if char.hop.ground_ticks >= HOP_SETTLE_TICKS {
			k := min(CHARACTER_GROUND_ACCEL * dt, 1.0)
			vel_xy += (wish - vel_xy) * k
			if !moving && len2_vec3(vel_xy) < 0.02 * 0.02 {
				vel_xy = {}
			}
		}
	} else if moving && !char.wallrun.active {
		wish_pace := len_vec3(wish)
		heading := pace > 1e-3 ? vel_xy * (1.0 / pace) : vec3{}
		wish_dir := wish_pace > 1e-3 ? wish * (1.0 / wish_pace) : vec3{}
		if pace > wish_pace && dot_vec3(heading, wish_dir) >= WALLRUN.reverse_dot {
			// Faster than legs could go: the air steers the heading and
			// keeps the pace. Straight back is the only way to shed it.
			k := min(CHARACTER_AIR_TURN * dt, 1.0)
			bent := norm_vec3(heading + (wish_dir - heading) * k)
			vel_xy = bent * pace
		} else {
			k := min(CHARACTER_AIR_ACCEL * dt, 1.0)
			vel_xy += (wish - vel_xy) * k
		}
	}
	vel_xy = clamp_horizontal(vel_xy, CHARACTER_MAX_SPEED)
	// Stance transitions share the same contact response. Switching back to
	// axis-separated movement at slide exit discarded tangential momentum.
	character_sweep_xy(char, input, vel_xy, dt)
}

@(private)
clamp_horizontal :: proc(v: vec3, limit: f32) -> vec3 {
	l2 := v.x * v.x + v.y * v.y
	if l2 <= limit * limit {
		return v
	}
	k := limit / math.sqrt(l2)
	return {v.x * k, v.y * k, v.z}
}

@(private)
simulate_character_move_z :: proc(char: ^Character_State, input: Input_State, dt: f32) {
	// Walked off a crate or a tower: nothing under the feet any more.
	if char.on_ground && char.pos.z > WORLD_FLOOR_Z + 0.001 {
		below := char.pos - vec3{0, 0, CHARACTER_GROUND_PROBE_M}
		if !simulate_character_blocked(below,character_height(char^)) {
			char.on_ground = false
		}
	}

	on_floor := char.pos.z <= WORLD_FLOOR_Z + 0.001
	if on_floor && char.vel.z <= 0 && !char.on_ground {
		char.pos.z = WORLD_FLOOR_Z
		character_touchdown(char)
	}

	if !char.on_ground {
		gravity := char.wallrun.active ? wallrun_gravity(char.wallrun) : CHARACTER_GRAVITY
		if char.wallrun.active && char.vel.z > 0 { gravity = CHARACTER_GRAVITY*WALLRUN.rise_gravity }
		char.vel.z -= gravity * dt
		if char.wallrun.active { char.vel.z = max(char.vel.z, -WALLRUN.max_fall) }
		// Sweep vertical travel too: a single endpoint can skip a thin ledge
		// between hull samples after a fast fall. Close the first contact for
		// both landings and ceilings without discarding horizontal momentum.
		distance:=char.vel.z*dt
		sweeps:=max(int(math.ceil(abs(distance)/CHARACTER_SWEEP_STEP_M)),1)
		step:=vec3{0,0,distance/f32(sweeps)}
		height:=character_height(char^)
		for _ in 0..<sweeps {
			try:=char.pos+step
			if try.z<=WORLD_FLOOR_Z {
				char.pos.z=WORLD_FLOOR_Z
				character_touchdown(char)
				break
			}
			if simulate_character_blocked(try,height) {
				lo:f32=0; hi:f32=1
				for _ in 0..<12 {
					mid:=(lo+hi)*0.5
					if simulate_character_blocked(char.pos+step*mid,height) { hi=mid } else { lo=mid }
				}
				char.pos+=step*lo
				if step.z<0 { character_touchdown(char) } else { char.vel.z=0 }
				break
			}
			char.pos=try
		}
	}

	// Jump after the fall has been resolved, so a press waiting in the buffer
	// leaves on the very tick the feet arrive. Nothing here touches the
	// horizontal speed: what carries is whatever the grip has not taken yet.
	if char.on_ground && char.hop.buffer_ticks > 0 {
		char.on_ground = false
		char.vel.z = CHARACTER_JUMP_VELOCITY
		char.hop.buffer_ticks = 0
		char.hop.ground_ticks = 0
	} else if char.on_ground && char.hop.ground_ticks < HOP_GROUND_TICKS_MAX {
		char.hop.ground_ticks += 1
	}
}

// Feet meet something solid. Records what they hit it with before the fall is
// stopped, so the server can charge for a hard landing.
@(private)
character_touchdown :: proc(char: ^Character_State) {
	char.wallrun = {}
	char.hop.air_jumps_used=0
	char.landing = Landing{
		fall_speed = max(-char.vel.z, 0),
		run_speed  = math.sqrt(char.vel.x * char.vel.x + char.vel.y * char.vel.y),
	}
	char.vel.z = 0
	char.on_ground = true
	char.hop.ground_ticks = 0
}

// Cylinder collision against the world. Samples points on the character cylinder.
@(private)
simulate_character_blocked :: proc(pos: vec3, height: f32 = CHARACTER_HEIGHT_M) -> bool {
	for o in CHARACTER_COLLISION_SAMPLES {
		if !world_point_free(pos + character_collision_sample(o,height), CHARACTER_RADIUS_M, true) {
			return true
		}
	}
	return false
}

// Rock can end up round a body that did nothing wrong: a tower rebuilds or
// settles onto it, or a blast lifts its feet under a bump. The sweeps only
// ever stop a move, so from in there every move is stopped and the body is
// stuck for good. Walk it straight out from the tower's axis instead, a little
// a tick so it reads as a shove and not a teleport.
CHARACTER_EASE_OUT_M :: f32(0.08)

@(private)
character_ease_out_of_rock :: proc(char: ^Character_State) {
	if g_towers == nil {
		return
	}
	for i in 0 ..< g_towers.count {
		t := &g_towers.towers[i]
		out := vec3{char.pos.x - t.base.x, char.pos.y - t.base.y, 0}
		reach := tower_outer_radius(t) + 2 * CHARACTER_RADIUS_M
		if t.live_count == 0 || len2_vec3(out) > reach * reach {
			continue
		}
		height := character_height(char^)
		if !simulate_character_blocked(char.pos, height) {
			return
		}
		out = len2_vec3(out) > 1e-6 ? norm_vec3(out) : vec3{1, 0, 0}
		// Usually it is a graze, so stop as soon as the body is clear.
		STEPS :: 8
		for _ in 0 ..< STEPS {
			char.pos += out * (CHARACTER_EASE_OUT_M / STEPS)
			if !simulate_character_blocked(char.pos, height) {
				return
			}
		}
		return
	}
}

character_collision_sample :: proc(o: vec3, height: f32) -> vec3 {
	return {o.x,o.y,o.z*height/CHARACTER_HEIGHT_M}
}

CHARACTER_COLLISION_SAMPLES :: [6]vec3{
		{0, 0, 0.12},
		{0, 0, 0.32},
		{0, 0, CHARACTER_HEIGHT_M * 0.45},
		{0, 0, CHARACTER_HEIGHT_M * 0.88},
		{CHARACTER_RADIUS_M * 0.7, 0, CHARACTER_HEIGHT_M * 0.5},
		{-CHARACTER_RADIUS_M * 0.7, 0, CHARACTER_HEIGHT_M * 0.5},
}

// Simulate the entire world for one tick (server).
simulate_world_step :: proc(world: ^Entity_World) {
	for i in 1..<MAX_ENTITIES {
		if !world.characters[i].active {
			continue
		}
		char := world.characters[i]
		simulate_character_step(&char, world.inputs[i], SIMULATION_DT)
		world.characters[i] = char
	}
}

// A blast throws a body along `dir` in all three axes: one under the feet
// throws it up, one beside it throws it sideways. However flat or downward the
// shove, at least BLAST_MIN_LIFT of it goes upward, so the feet leave the floor
// and ground friction cannot swallow the throw on the next tick. Lift adds to a
// rise already under way, which is what makes jumping into your own orb go
// higher than standing on it.
BLAST_MIN_LIFT :: f32(0.35)

character_apply_blast :: proc(char: ^Character_State, dir: vec3, strength: f32) {
	if char.dead || strength <= 0 {
		return
	}
	d := norm_vec3(dir)
	if len2_vec3(d) < 0.5 {
		d = {0, 0, 1}
	}
	vel_xy := clamp_horizontal(vec3{char.vel.x + d.x * strength, char.vel.y + d.y * strength, 0}, CHARACTER_MAX_SPEED)
	char.vel.x = vel_xy.x
	char.vel.y = vel_xy.y
	char.vel.z = min(max(char.vel.z, 0) + max(d.z, BLAST_MIN_LIFT) * strength, CHARACTER_MAX_RISE)
	character_leave_ground(char)
}

// Up off the floor now, so the next tick flies rather than grips.
character_leave_ground :: proc(char: ^Character_State) {
	wallrun_interrupt(char)
	char.on_ground = false
	char.hop.ground_ticks = 0
	slide_stance(char,{}) // external launch ends sliding immediately, with clearance
	if char.pos.z <= WORLD_FLOOR_Z {
		char.pos.z = WORLD_FLOOR_Z + 0.01
	}
}
