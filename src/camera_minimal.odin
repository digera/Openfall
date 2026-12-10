package main

import "core:math"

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

camera_safe_eye :: proc(c: Character_State, desired: vec3) -> vec3 {
	// Start at a point already checked by the physical hull, rather than a
	// potentially displaced render position. Sweep the whole segment: its far
	// endpoint can be clear even when interpolation crossed a thin wall.
	anchor:=c.pos+character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
	delta:=desired-anchor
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
	return desired
}
