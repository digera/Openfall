package main

import "core:math"

WALLRUN_COURSE :: #config(WALLRUN_COURSE, false)
WALLRUN_DEBUG :: #config(WALLRUN_DEBUG, WALLRUN_COURSE)
WALLRUN_TUNNEL_DEMO :: #config(WALLRUN_TUNNEL_DEMO, false)
WALLRUN_SLIDE_CYCLE_COURSE :: #config(WALLRUN_SLIDE_CYCLE_COURSE,false)
#assert(!WALLRUN_TUNNEL_DEMO || WALLRUN_COURSE)
WALLRUN_GEOMETRY_DEMO :: #config(WALLRUN_GEOMETRY_DEMO, 0) // 1 angled, 2 short, 3 corner, 4 bend, 5 segments, 6 ore
#assert(WALLRUN_GEOMETRY_DEMO>=0 && WALLRUN_GEOMETRY_DEMO<=6)
#assert(WALLRUN_GEOMETRY_DEMO==0 || (WALLRUN_COURSE && !WALLRUN_TUNNEL_DEMO))
#assert(!WALLRUN_SLIDE_CYCLE_COURSE || (WALLRUN_COURSE && WALLRUN_GEOMETRY_DEMO==0 && !WALLRUN_TUNNEL_DEMO))
WALLRUN_ORE_SPAWN :: vec3{-61.066,-74.3,3.401} // platform top plus padded foot-sample clearance
WALLRUN_ORE_BREAK_DEMO :: #config(WALLRUN_ORE_BREAK_DEMO,false)
#assert(!WALLRUN_ORE_BREAK_DEMO || WALLRUN_GEOMETRY_DEMO==6)
WALLRUN_ORE_FAST_DEMO :: #config(WALLRUN_ORE_FAST_DEMO,false)
#assert(!WALLRUN_ORE_FAST_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO))
WALLRUN_ORE_SEAM_DEMO :: #config(WALLRUN_ORE_SEAM_DEMO,false)
#assert(!WALLRUN_ORE_SEAM_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO))
WALLRUN_ORE_REVERSE_DEMO :: #config(WALLRUN_ORE_REVERSE_DEMO,false)
#assert(!WALLRUN_ORE_REVERSE_DEMO || WALLRUN_ORE_SEAM_DEMO)
WALLRUN_ORE_CHAIN_DEMO :: #config(WALLRUN_ORE_CHAIN_DEMO,false)
#assert(!WALLRUN_ORE_CHAIN_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO && !WALLRUN_ORE_SEAM_DEMO && !WALLRUN_ORE_FAST_DEMO))
WALLRUN_ORE_CHAIN_BASES :: [3]vec3{{-62,-72,0},{-58.785416,-71.5875,0},{-59.97842,-68.55804,0}}
#assert(len(WALLRUN_ORE_CHAIN_BASES)<=MAX_PYLONS)
WALLRUN_ORE_REVERSE_SPAWN :: vec3{-61.066,-69.5,3.401}

Wallrun_State :: struct {
	active: bool,
	normal: vec3,
	locked_normal: vec3,
	locked_plane: f32,
	ticks, lock_ticks, grace_ticks: u8,
	surface: u8, // static solid index + 1, then ore tower indices; zero is unknown/floor
	locked_surfaces: u32, // connected solid pieces or the departed ore tower
}

WALLRUN_SURFACE_COUNT :: NUM_SOLID_BOXES+MAX_PYLONS
#assert(WALLRUN_SURFACE_COUNT<=32)
WALLRUN_SURFACE_BITS :: u32((u64(1)<<WALLRUN_SURFACE_COUNT)-1)

wallrun_solids_touch :: proc(a,b: ^World_Box) -> bool {
	tolerance:=WALLRUN.surface_join_tolerance
	if abs(a.center.z-b.center.z)>a.half.z+b.half.z+tolerance { return false }
	ax:=vec3{math.cos(a.yaw),math.sin(a.yaw),0}; ay:=vec3{-ax.y,ax.x,0}
	bx:=vec3{math.cos(b.yaw),math.sin(b.yaw),0}; by:=vec3{-bx.y,bx.x,0}
	axes:=[4]vec3{ax,ay,bx,by}
	d:=b.center-a.center
	for axis in axes {
		ra:=a.half.x*abs(dot_vec3(ax,axis))+a.half.y*abs(dot_vec3(ay,axis))
		rb:=b.half.x*abs(dot_vec3(bx,axis))+b.half.y*abs(dot_vec3(by,axis))
		if abs(dot_vec3(d,axis))>ra+rb+tolerance { return false }
	}
	return true
}

// Static solids are few, so compute their touching component only on departure.
// A bit mask makes every subsequent lock test constant-time and replayable.
wallrun_surface_component :: proc(surface: u8) -> u32 {
	if surface==0 || int(surface)>WALLRUN_SURFACE_COUNT { return 0 }
	mask:=u32(1)<<uint(surface-1)
	if int(surface)>NUM_SOLID_BOXES { return mask } // each ore tower has stable identity through mining/rebuild
	visited:u32=0
	for _ in 0..<NUM_SOLID_BOXES {
		index:= -1
		for i in 0..<NUM_SOLID_BOXES {
			bit:=u32(1)<<uint(i)
			if mask&bit!=0 && visited&bit==0 { index=i; break }
		}
		if index<0 { break }
		visited|=u32(1)<<uint(index)
		for i in 0..<NUM_SOLID_BOXES {
			bit:=u32(1)<<uint(i)
			if mask&bit==0 && wallrun_solids_touch(&world_solid_boxes[index],&world_solid_boxes[i]) { mask|=bit }
		}
	}
	return mask
}

wallrun_speed :: proc(v: vec3) -> f32 { return math.sqrt(v.x*v.x + v.y*v.y) }

wallrun_wish :: proc(input: Input_State) -> vec3 {
	return norm_vec3(camera_forward(input.yaw, 0)*input.move_fwd + camera_right(input.yaw)*input.move_str)
}

// Probe the same cylinder samples used for movement. The returned face normal
// comes from collision geometry, not from camera direction or a guessed axis.
wallrun_probe :: proc(pos, dir: vec3, reach: f32) -> (normal: vec3, surface: u8, ok: bool) {
	heights := [2]f32{CHARACTER_HEIGHT_M*0.45, CHARACTER_HEIGHT_M*0.88}
	offsets := [3]f32{0, CHARACTER_RADIUS_M*0.7, -CHARACTER_RADIUS_M*0.7}
	nearest:f32=2
	for z in heights {
		for x in offsets {
			from := pos + vec3{x, 0, z}
			to := from + dir*reach
			if world_point_free(from, CHARACTER_RADIUS_M, true) && !world_point_free(to, CHARACTER_RADIUS_M, true) {
				// Find the first blocked point in the union. A deep endpoint can
				// lie inside an adjacent box's end cap and report the wrong face.
				lo:f32=0; hi:f32=1
				for _ in 0..<12 {
					mid:=(lo+hi)*0.5
					if world_point_free(lerpv3(from,to,mid),CHARACTER_RADIUS_M,true) { lo=mid } else { hi=mid }
				}
				candidate:u8
				n := world_surface_normal(lerpv3(from,to,lo), lerpv3(from,to,hi), CHARACTER_RADIUS_M, true, &candidate)
				if abs(n.z) <= WALLRUN.max_normal_z && hi<nearest {
					// Sample order must not select a farther rounded cap over
					// the flat face already nearest to another body sample.
					nearest=hi; normal=norm_vec3(vec3{n.x,n.y,0}); surface=candidate; ok=true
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
	w.locked_surfaces = wallrun_surface_component(w.surface)
	w.lock_ticks = WALLRUN.lock_ticks
	w.grace_ticks = grace ? WALLRUN.grace_ticks : 0
}

wallrun_locked :: proc(char: ^Character_State, n: vec3, surface: u8 = 0) -> bool {
	w := &char.wallrun
	if w.lock_ticks==0 { return false }
	if surface>0 && int(surface)<=WALLRUN_SURFACE_COUNT && w.locked_surfaces!=0 {
		return w.locked_surfaces&(u32(1)<<uint(surface-1))!=0 && dot_vec3(n,w.locked_normal)>=WALLRUN.corner_normal_match
	}
	// The plane was recorded in locked_normal's basis. Testing it with a new
	// normal makes a shallow face change depend on distance from world origin.
	return dot_vec3(n,w.locked_normal)>WALLRUN.normal_match && abs(dot_vec3(char.pos, w.locked_normal) - w.locked_plane) < WALLRUN.plane_match
}

// Rounded padding is the player's collision envelope, not a curved wall.
// At a grazing end cap, use the adjacent real face only when the entire hull
// already clears its plane and remains inside the ordinary contact reach.
// This changes the run tangent, never position or collision response.
wallrun_face_normal :: proc(pos,n,wish: vec3,surface: u8) -> vec3 {
	if surface==0 || int(surface)>NUM_SOLID_BOXES || abs(n.z)>WALLRUN.max_normal_z { return n }
	b:=&world_solid_boxes[int(surface)-1]
	ax:=vec3{math.cos(b.yaw),math.sin(b.yaw),0}; ay:=vec3{-ax.y,ax.x,0}
	lx,ly:=dot_vec3(n,ax),dot_vec3(n,ay)
	if abs(lx)<1e-4 || abs(ly)<1e-4 { return n }
	axes:=[2]vec3{lx>0 ? ax : -ax,ly>0 ? ay : -ay}
	halves:=[2]f32{b.half.x,b.half.y}
	best:=n; best_alignment:=abs(dot_vec3(wish,n))
	for axis,i in axes {
		support:=CHARACTER_RADIUS_M+abs(axis.x)*CHARACTER_RADIUS_M*0.7
		gap:=dot_vec3(pos-b.center,axis)-halves[i]-support
		alignment:=abs(dot_vec3(wish,axis))
		if gap>= -1e-4 && gap<=WALLRUN.probe && dot_vec3(n,axis)>=WALLRUN.corner_normal_match && alignment<best_alignment {
			best=axis; best_alignment=alignment
		}
	}
	return best
}

wallrun_contact_matches :: proc(w: Wallrun_State,n: vec3,surface: u8,wish: vec3 = {}) -> bool {
	// A rounded cap and its flat side are one solid surface. Different solids
	// still use the shallow-bend tolerance, and sharp turns remain rejected.
	same_solid:=surface>0 && surface==w.surface && int(surface)<=NUM_SOLID_BOXES
	if same_solid {
		b:=&world_solid_boxes[int(surface)-1]
		c,s:=math.cos(b.yaw),math.sin(b.yaw)
		local_x,local_y:=c*n.x+s*n.y,-s*n.x+c*n.y
		// A radial end-cap normal has both local components. Straight input
		// must leave a trailing cap before tangent projection turns it behind
		// the wall; an incoming cap may still settle onto its flat side.
		if abs(local_x)>1e-4 && abs(local_y)>1e-4 && dot_vec3(wish,n)>WALLRUN.approach_dot { return false }
	}
	threshold:=same_solid ? WALLRUN.corner_normal_match : WALLRUN.normal_match
	return dot_vec3(n,w.normal)>=threshold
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

wallrun_enter :: proc(char: ^Character_State, input: Input_State, contact_normal: vec3, surface: u8 = 0) -> bool {
	w := &char.wallrun
	pace := wallrun_speed(char.vel)
	wish := wallrun_wish(input)
	n:=wallrun_face_normal(char.pos,contact_normal,wish,surface)
	if char.on_ground || char.dead || char.slide.crouched || pace < WALLRUN.min_speed || len2_vec3(wish) < 0.5 ||
	   abs(n.z) > WALLRUN.max_normal_z || wallrun_locked(char,n,surface) { return false }
	heading := vec3{char.vel.x,char.vel.y,0}/pace
	tangent := heading-n*dot_vec3(heading,n)
	if dot_vec3(heading,n) > WALLRUN.approach_dot || len_vec3(tangent) < WALLRUN.min_tangent ||
	   dot_vec3(wish,n) > WALLRUN.leave_input { return false }
	// Entry must be sustainable with the same input. Compare against the
	// surviving tangent: inward speed can mask reversal on a steep approach.
	if dot_vec3(wish,norm_vec3(tangent)) < WALLRUN.reverse_dot { return false }
	// Explicit live stress fixture: seed capped entry momentum on both network
	// endpoints, then exercise ordinary curved sweeps, input and jumping.
	when WALLRUN_ORE_FAST_DEMO { if int(surface)>NUM_SOLID_BOXES || (WALLRUN_ORE_REVERSE_DEMO && surface==15) { pace=CHARACTER_MAX_SPEED } }
	w.active=true; w.normal=n; w.ticks=1; w.grace_ticks=0 // entry is the first attached tick
	w.surface=surface
	tangent=norm_vec3(tangent)*min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED)
	char.vel.x=tangent.x; char.vel.y=tangent.y
	char.vel.z=max(char.vel.z,-WALLRUN.entry_fall)
	// An early press uses the same serialized buffer as a ground jump. A
	// grounded jump already consumed it, so holding Space cannot auto-chain.
	if char.hop.buffer_ticks>0 { wallrun_jump(char) }
	return true
}

// Tick and curved substeps judge input on the current face before steering.
wallrun_input_accepts :: proc(wish,normal,velocity: vec3) -> bool {
	heading:=norm_vec3(velocity-normal*dot_vec3(velocity,normal))
	return len2_vec3(wish)>=0.5 && dot_vec3(wish,normal)<=WALLRUN.leave_input && dot_vec3(wish,heading)>=WALLRUN.reverse_dot
}

// Called before ordinary air steering, so entering never loses incoming speed.
// A fresh valid opposite contact wins over grace from a departed wall.
wallrun_tick :: proc(char: ^Character_State, input: Input_State, pressed: bool, dt: f32) {
	w := &char.wallrun
	if char.on_ground || char.dead { w^ = {}; return }
	if w.lock_ticks > 0 { w.lock_ticks -= 1 }
	wish := wallrun_wish(input)
	if w.active {
		previous_normal,previous_surface:=w.normal,w.surface
		n, surface, contact := wallrun_probe(char.pos, -w.normal, WALLRUN.probe)
		n=wallrun_face_normal(char.pos,n,wish,surface)
		valid:=contact && wallrun_contact_matches(w^,n,surface,wish)
		if valid { w.normal=n; w.surface=surface }
		// Jump uses a fresh compatible face when one exists. If contact just
		// vanished, keep the last valid launch instead of losing the press.
		// It still takes priority over input rejection and duration expiry.
		if pressed { wallrun_jump(char); return }
		if !valid {
			wallrun_leave(char, true)
			return
		}
		// Resolve the present face before judging input. Rejecting it must not
		// rotate momentum for one tick; grace jumps still use this real contact.
		v:=vec3{char.vel.x,char.vel.y,0}
		heading:=norm_vec3(v-n*dot_vec3(v,n))
		if w.ticks>=WALLRUN.max_ticks || !wallrun_input_accepts(wish,n,v) {
			wallrun_leave(char,true)
			return
		}
		w.ticks += 1
		// A receding face produces no collision to turn us. Follow its tangent
		// while contact is valid, preserving pace instead of drifting off it.
		if int(surface)>NUM_SOLID_BOXES && surface==previous_surface {
			// A straight tangent step drifts outward on a curved ore surface.
			// Lead the observed turn by half a tick, changing velocity only;
			// actual contact normals still govern input, jumps and camera roll.
			lead:=norm_vec3(n+(n-previous_normal)*WALLRUN.curve_lead)
			heading=norm_vec3(v-lead*dot_vec3(v,lead))
		}
		tangent:=heading*wallrun_speed(v)
		char.vel.x=tangent.x; char.vel.y=tangent.y
		return
	}
	if wallrun_try_contact(char,input,dt) { return }
	if pressed && w.grace_ticks>0 { wallrun_jump(char); return }
	if w.grace_ticks>0 { w.grace_ticks-=1 }
}

wallrun_try_contact :: proc(char: ^Character_State, input: Input_State, dt: f32) -> bool {
	pace := wallrun_speed(char.vel)
	wish := wallrun_wish(input)
	if pace < WALLRUN.min_speed || len2_vec3(wish) < 0.5 { return false }
	heading := vec3{char.vel.x, char.vel.y, 0}/pace
	// Include both sides for a grazing entry; the velocity probe catches fast
	// approaches before the swept collision has a chance to remove momentum.
	dirs := [3]vec3{heading, camera_right(input.yaw), -camera_right(input.yaw)}
	for dir in dirs {
		n, _, found := wallrun_probe(char.pos, dir, WALLRUN.probe + pace*dt)
		if !found || dot_vec3(heading, n) > WALLRUN.approach_dot { continue }
		tangent := heading - n*dot_vec3(heading, n)
		if len_vec3(tangent) < WALLRUN.min_tangent || dot_vec3(wish, n) > WALLRUN.leave_input { continue }
		// Only attach within the short contact probe, never magnetize across a gap.
		near_normal,surface,near:=wallrun_probe(char.pos,-n,WALLRUN.probe)
		if !near { continue }
		if wallrun_enter(char,input,near_normal,surface) { return true }
	}
	return false
}

// Locate a contact using exactly the cylinder samples used by blocked().
// A binary search closes only the free part of a swept substep. Remaining
// travel slides along the actual face, avoiding stair-stepping on rotated boxes.
wallrun_collision_normal :: proc(from, blocked: vec3, height: f32, surface: ^u8 = nil) -> vec3 {
	if surface!=nil { surface^=0 }
	for sample in CHARACTER_COLLISION_SAMPLES {
		o:=character_collision_sample(sample,height)
		if !world_point_free(blocked+o,CHARACTER_RADIUS_M,true) {
			return world_surface_normal(from+o,blocked+o,CHARACTER_RADIUS_M,true,surface)
		}
	}
	return {}
}

character_sweep_xy :: proc(char: ^Character_State, input: Input_State, velocity: vec3, dt: f32) {
	char.vel.x=velocity.x; char.vel.y=velocity.y
	height:=character_height(char^)
	curve_follow:=char.wallrun.active && int(char.wallrun.surface)>NUM_SOLID_BOXES
	if char.wallrun.active && !curve_follow && g_towers!=nil {
		// A flat face can end on receding ore within this tick. Look ahead
		// only to choose a shorter sweep schedule; all actual continuation
		// still requires the ordinary short probe and compatible real face.
		_,surface,contact:=wallrun_probe(char.pos+vec3{velocity.x,velocity.y,0}*dt,-char.wallrun.normal,WALLRUN.probe+wallrun_speed(velocity)*dt)
		curve_follow=contact && int(surface)>NUM_SOLID_BOXES
	}
	step_limit:=curve_follow ? WALLRUN.curve_step : CHARACTER_SWEEP_STEP_M
	sweeps:=max(int(math.ceil(wallrun_speed(velocity)*dt/step_limit)),1)
	for sweep in 0..<sweeps {
		if sweep>0 && char.wallrun.active && curve_follow {
			// Follow curvature between short swept steps. A fast full tick can
			// rotate past the continuity limit or drift beyond contact reach.
			// Timers and gravity still advance once; no position is corrected.
			w:=&char.wallrun
			n,surface,contact:=wallrun_probe(char.pos,-w.normal,WALLRUN.probe)
			wish:=wallrun_wish(input)
			n=wallrun_face_normal(char.pos,n,wish,surface)
			if contact && wallrun_contact_matches(w^,n,surface,wish) {
				v:=vec3{char.vel.x,char.vel.y,0}
				// A compatible neighboring face continues this run. Curvature
				// anticipation belongs only to successive samples on one ore;
				// do not bend past a flat face or manufacture a new entry boost.
				lead:=n
				if surface==w.surface && int(surface)>NUM_SOLID_BOXES { lead=norm_vec3(n+(n-w.normal)*WALLRUN.curve_lead) }
				w.normal=n; w.surface=surface
				if wallrun_input_accepts(wish,n,v) {
					tangent:=norm_vec3(v-lead*dot_vec3(v,lead))*wallrun_speed(v)
					char.vel.x=tangent.x; char.vel.y=tangent.y
				} else {
					// Release on this real face before turning momentum. The
					// remaining swept travel still runs, using the retained pace.
					wallrun_leave(char,true)
				}
			} else { wallrun_leave(char,true) }
		}
		remaining:=dt/f32(sweeps)
		for _ in 0..<3 {
			v:=vec3{char.vel.x,char.vel.y,0}
			step:=v*remaining
			if len2_vec3(step)<1e-12 { break }
			end:=char.pos+step
			if !simulate_character_blocked(end,height) { char.pos=end; break }
			lo: f32=0; hi: f32=1
			for _ in 0..<12 {
				mid:=(lo+hi)*0.5
				if simulate_character_blocked(char.pos+step*mid,height) { hi=mid } else { lo=mid }
			}
			surface:u8
			n:=wallrun_collision_normal(char.pos+step*lo,char.pos+step*hi,height,&surface)
			char.pos+=step*lo
			remaining*=1-lo
			if abs(n.z)>WALLRUN.max_normal_z { char.vel.x=0; char.vel.y=0; break }
			n=norm_vec3(vec3{n.x,n.y,0})
			if char.wallrun.active && !wallrun_contact_matches(char.wallrun,n,surface,wallrun_wish(input)) {
				wallrun_leave(char,true)
			}
			if !char.wallrun.active && wallrun_enter(char,input,n,surface) {
				if char.wallrun.active && int(surface)>NUM_SOLID_BOXES && step_limit>WALLRUN.curve_step {
					// Attachment happened inside an ordinary collision sweep.
					// Subdivide all unspent time using the newly active curved
					// step limit, rather than finishing the old long steps.
					// The resumed sweep already has the short limit, so it
					// cannot recurse again. Timers/gravity stay with the caller.
					time_left:=remaining+dt*f32(sweeps-sweep-1)/f32(sweeps)
					character_sweep_xy(char,input,char.vel,time_left)
					return
				}
				continue
			}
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
	// camera_view_basis tilts up toward -right for positive roll. The camera's
	// up vector must lean along the outward normal, away from the contacted wall.
	return w.active ? -dot_vec3(w.normal, camera_right(yaw))*WALLRUN.tilt_radians : 0
}

wallrun_roll_step :: proc(current: f32, w: Wallrun_State, yaw, dt: f32) -> f32 {
	return current + (wallrun_roll_target(w,yaw)-current)*(1-math.exp(-max(dt,0)*WALLRUN.tilt_rate))
}

// Opt-in course uses the existing box renderer and collision representation.
// South apron: parallel corridor; east: 30-degree wall and short segments;
// north: a right-angle inside corner. Ordinary arena data is untouched.
wallrun_course_init :: proc() {
	when WALLRUN_SLIDE_CYCLE_COURSE { wallrun_slide_cycle_course_init(); return }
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
	world_solid_boxes[8] = {center={42,-82,1.6}, half={5,2,0.3}} // low slide tunnel
	world_solid_boxes[9] = {center={-45,-52.5,4},half={10,0.5,4}}
	world_solid_boxes[10] = {half={10,0.5,4},yaw=-0.14}
	world_solid_boxes[10].center=vec3{-35,-52,4}+box_unrot(&world_solid_boxes[10],{10,-0.5,0})
	world_solid_boxes[11]={center={-46,-64.5,4},half={2,0.5,4}}
	world_solid_boxes[12]={center={-40,-64.5,4},half={2,0.5,4}}
	world_solid_boxes[13]={center={-61.066,-74,1.65},half={0.55,0.75,1.65}} // ore approach platform
	when WALLRUN_ORE_REVERSE_DEMO { wallrun_ore_reverse_course_init() }
	else when WALLRUN_ORE_SEAM_DEMO { wallrun_ore_seam_init() }
}

wallrun_slide_cycle_course_init :: proc() {
	// Long open apron: enough travel for four wall/landing/slide loops, with
	// no opposite wall interrupting the intentional return to the ground.
	for &b in world_floor_boxes { b={center={0,0,7},half={600,600,7}} }
	for &b in world_solid_boxes { b={center={590,590,4},half={1,1,4}} }
	world_solid_boxes[0]={center={0,-74,4},half={500,0.5,4}}
}

wallrun_ore_seam_init :: proc() {
	world_solid_boxes[14]={center={-61.75,-62,2.5},half={0.3,10,2.5}}
}

wallrun_ore_reverse_course_init :: proc() {
	wallrun_ore_seam_init()
	world_solid_boxes[13].center={WALLRUN_ORE_REVERSE_SPAWN.x,WALLRUN_ORE_REVERSE_SPAWN.y,1.65}
}

// Opt-in ore section: a surviving crown exposes the real cylindrical core.
// Use the normal tower representation so collision, rendering and snapshots
// exercise the same path as arena ore. Both endpoints rebuild it on reset.
wallrun_ore_course_init :: proc(world: ^Tower_World) {
	t:=&world.towers[0]
	t^={pylon_id=0,base={-62,-72,0},owner=.None,ore=.Gold,tough=1,
		max_count=3,node_radius=0.5,stack_step=2,design_height=5,design_radius=0.8}
	tower_build_full(t)
	for index in 0..<2 { t.nodes[index].alive=false; t.nodes[index].hp=0 }
	tower_resort_nodes(t); tower_recompute(t)
	world.dirty[0]=true
	when WALLRUN_ORE_CHAIN_DEMO { wallrun_ore_chain_init(world) }
}

// Tall exposed cores leave room above a sustained airborne chain. Each next
// core lies across the ordinary sprint-speed launch path from its predecessor.
wallrun_ore_chain_init :: proc(world: ^Tower_World) {
	world.count=max(world.count,len(WALLRUN_ORE_CHAIN_BASES))
	for base,index in WALLRUN_ORE_CHAIN_BASES {
		t:=&world.towers[index]
		t^={pylon_id=Pylon_ID(index),base=base,owner=.None,ore=.Gold,tough=1,
			max_count=8,node_radius=0.5,stack_step=2,design_height=15,design_radius=0.8}
		tower_build_full(t)
		for node_index in 0..<7 { t.nodes[node_index].alive=false; t.nodes[node_index].hp=0 }
		tower_resort_nodes(t); tower_recompute(t)
		world.dirty[index]=true
	}
}
