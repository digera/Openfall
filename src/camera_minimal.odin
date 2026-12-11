package main

import "core:math"

camera_strafe_roll_step :: proc(current: f32, velocity: vec3, wall_active: bool, yaw,dt: f32) -> f32 {
	target:=wall_active ? 0 : -dot_vec3(velocity,camera_right(yaw))*MOVEMENT_CAMERA.strafe_roll_per_speed
	// The rendered bank adds this to the wall tilt. Match its exponential
	// easing so a hitch cannot snap away residual lean on entry or departure.
	return current+(target-current)*(1-math.exp(-max(dt,0)*MOVEMENT_CAMERA.strafe_roll_rate))
}

camera_landing_step :: proc(dip,velocity,dt: f32) -> (f32,f32) {
	if dt<=0 { return dip,velocity }
	// Exact damped-spring evolution. Frame-sized Euler steps inject energy
	// on a hitch; this keeps the same response regardless of frame partition.
	k:=MOVEMENT_CAMERA.landing_stiffness
	g:=MOVEMENT_CAMERA.landing_damping*0.5
	discriminant:=k-g*g
	decay:=math.exp(-g*dt)
	if discriminant>0.0001 {
		w:=math.sqrt(discriminant)
		c:=math.cos(w*dt); s:=math.sin(w*dt)
		return decay*(dip*c+(velocity+g*dip)*s/w),
		       decay*(velocity*c-(g*velocity+k*dip)*s/w)
	}
	if discriminant< -0.0001 {
		w:=math.sqrt(-discriminant)
		r1:=-g+w; r2:=-g-w
		a:=(velocity-r2*dip)/(r1-r2); b:=dip-a
		p:=a*math.exp(r1*dt); q:=b*math.exp(r2*dt)
		return p+q,r1*p+r2*q
	}
	a:=velocity+g*dip
	return decay*(dip+a*dt),decay*(velocity-g*a*dt)
}

// View-direction helpers shared by the simulation and every client

camera_forward :: proc(yaw, pitch: f32) -> vec3 {
	cp := math.cos(pitch)
	return {math.cos(yaw) * cp, math.sin(yaw) * cp, math.sin(pitch)}
}

camera_right :: proc(yaw: f32) -> vec3 {
	return {math.sin(yaw), -math.cos(yaw), 0}
}

// Shared with behavioral tests so bank direction is checked in the exact basis
// used by the renderer, including pitched views.
camera_view_basis :: proc(yaw, pitch, roll: f32) -> (right, up, forward: vec3) {
	forward=camera_forward(yaw,pitch)
	r:=camera_right(yaw)
	u:=norm_vec3(cross_vec3(r,forward))
	c:=math.cos(roll); s:=math.sin(roll)
	return r*c+u*s, u*c-r*s, forward
}

// Exact segment interval for the square-padded box used by camera occupancy.
// The lower Z tolerance intentionally matches box_contains, not symmetric pad.
camera_box_interval :: proc(b: ^World_Box, from,to: vec3, pad: f32) -> (enter,leave: f32, hit: bool) {
	p:=box_local(b,from); d:=box_local(b,to)-p
	enter=0; leave=1
	for axis in 0..<3 {
		low:= -b.half[axis]-pad; high:=b.half[axis]+pad
		if axis==2 { low= -b.half.z-0.05 }
		if abs(d[axis])<1e-8 {
			if p[axis]<low || p[axis]>high { return 0,0,false }
			continue
		}
		a:=(low-p[axis])/d[axis]; z:=(high-p[axis])/d[axis]
		if a>z { a,z=z,a }
		enter=max(enter,a); leave=min(leave,z)
		if enter>leave { return 0,0,false }
	}
	return enter,leave,true
}

camera_sphere_interval :: proc(from,to,center: vec3, radius: f32) -> (enter,leave:f32, hit:bool) {
	// Wider arithmetic avoids cancellation on shallow tangencies. Inputs and
	// returned positions remain the same f32 values as point occupancy.
	a,b,c:f64
	for axis in 0..<3 {
		d:=f64(to[axis])-f64(from[axis]); p:=f64(from[axis])-f64(center[axis])
		a+=d*d; b+=p*d; c+=p*p
	}
	c-=f64(radius)*f64(radius)
	if a<1e-24 { return 0,1,c<=0 }
	disc:=b*b-a*c
	if disc<0 { return 0,0,false }
	root:=math.sqrt(disc)
	lo:=max((-b-root)/a,0); hi:=min((-b+root)/a,1)
	return f32(lo),f32(hi),lo<=hi
}

camera_ore_interval :: proc(world:^Tower_World, from,to:vec3, pad:f32) -> (enter,leave:f32, hit:bool) {
	enter=2
	for i in 0..<world.count {
		t:=&world.towers[i]
		if t.live_count==0 { continue }
		p:=tower_to_local(t,from); q:=tower_to_local(t,to)
		// Occupancy clips both the exposed core and live spheres to this bound.
		bound_in,bound_out,bound_hit:=tower_bound_clip(p,q-p,-pad,t.core_height+pad,tower_outer_radius(t)+pad,1)
		if !bound_hit { continue }
		if tower_core_exposed(t) {
			a,b,ok:=tower_bound_clip(p,q-p,-pad,t.core_height+pad,CORE_RADIUS+pad,1)
			a=max(a,bound_in); b=min(b,bound_out)
			if ok && a<=b && a<enter { enter=a; leave=b; hit=true }
		}
		for idx in 0..<t.max_count {
			if !t.nodes[idx].alive { continue }
			a,b,ok:=camera_sphere_interval(p,q,tower_node_spiral_pos(t,idx),tower_node_radius(t,idx)+pad)
			a=max(a,bound_in); b=min(b,bound_out)
			if ok && a<=b && a<enter { enter=a; leave=b; hit=true }
		}
	}
	return
}

camera_floor_gap :: proc(from,to:vec3, pad:f32) -> (enter,leave:f32, hit:bool) {
	// Floors are a union of inward-padded boxes. Find the end of connected
	// coverage from the anchor, not merely the exit of its first floor box.
	intervals:[NUM_FLOOR_BOXES]struct { enter,leave:f32 }
	for &box,index in world_floor_boxes {
		a,b,ok:=camera_box_interval(&box,from,to,-pad)
		intervals[index]=ok ? {a,b} : {2,0}
	}
	covered:f32
	for _ in 0..<NUM_FLOOR_BOXES {
		previous:=covered
		for span in intervals {
			if span.enter<=covered { covered=max(covered,span.leave) }
		}
		if covered>=1 { return 1,1,false }
		if covered==previous { break }
	}
	next:f32=1
	for span in intervals {
		if span.enter>covered { next=min(next,span.enter) }
	}
	return covered,next,true
}

camera_safe_eye :: proc(c: Character_State, desired: vec3) -> vec3 {
	// Start at a point already checked by the physical hull, rather than a
	// potentially displaced render position. Sweep the whole segment: its far
	// endpoint can be clear even when interpolation crossed a thin wall.
	anchor:=c.pos+character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
	target:=desired; nearest:f32=2
	for &box in world_solid_boxes {
		enter,leave,hit:=camera_box_interval(&box,anchor,desired,MOVEMENT_CAMERA.clearance)
		if hit && enter<nearest {
			// A shallow corner intersection can fit between every spaced
			// sample. End inside the earliest box so the existing sweep and
			// bisection must encounter it, while still checking floors/ore.
			nearest=enter; target=anchor+(desired-anchor)*((enter+leave)*0.5)
		}
	}
	if g_towers!=nil {
		enter,leave,hit:=camera_ore_interval(g_towers,anchor,desired,MOVEMENT_CAMERA.clearance)
		if hit && enter<nearest { nearest=enter; target=anchor+(desired-anchor)*((enter+leave)*0.5) }
	}
	enter,leave,hit:=camera_floor_gap(anchor,desired,MOVEMENT_CAMERA.clearance)
	if hit && enter<nearest { target=anchor+(desired-anchor)*((enter+leave)*0.5) }
	delta:=target-anchor
	steps:=max(int(math.ceil(len_vec3(delta)/MOVEMENT_CAMERA.clearance)),1)
	last:=anchor
	for step in 1..=steps {
		next:=anchor+delta*(f32(step)/f32(steps))
		if !world_point_free(next,MOVEMENT_CAMERA.clearance) {
			free,_:=world_last_free(last,next,MOVEMENT_CAMERA.clearance)
			return free
		}
		last=next
	}
	return target
}
