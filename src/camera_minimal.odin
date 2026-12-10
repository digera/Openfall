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
