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
