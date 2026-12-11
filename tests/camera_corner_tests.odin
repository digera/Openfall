package main

import "core:math"
import "core:fmt"

test_camera_corner_clearance :: proc() {
	test_camera_box_intervals()
	test_map()
	depths:=[4]f32{0.0002,0.001,0.005,0.02}; offsets:=[3]f32{0,0.013,0.027}
	signs:=[2]f32{-1,1}; cases,failures,control_failures:int
	for orientation in 0..<16 { for sx in signs { for sy in signs { for depth in depths { for offset in offsets {
		b:=&world_solid_boxes[0]; b^={center={0,0,5},half={1,1,5},yaw=f32(orientation)*math.PI/8}
		edge:=1+MOVEMENT_CAMERA.clearance; sum:=2*edge-depth
		start_x:f32=1.65+offset; end_y:f32=1.43
		c:=runner(); c.pos=b.center+box_unrot(b,{sx*start_x,sy*(sum-start_x),-1.81})
		assert(!simulate_character_blocked(c.pos),"corner camera fixture must start with a clear body")
		anchor:=c.pos+character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
		desired:=b.center+box_unrot(b,{sx*(sum-end_y),sy*end_y,anchor.z-b.center.z})
		assert(world_point_free(anchor,MOVEMENT_CAMERA.clearance) && world_point_free(desired,MOVEMENT_CAMERA.clearance))
		// This line is x+y=2*expanded_edge-depth in the chosen quadrant.
		// It enters the expanded X face before exiting the expanded Y face.
		t:=(start_x-edge)/(start_x-(sum-end_y))
		expected:=anchor+(desired-anchor)*t
		eye:=camera_safe_eye(c,desired)
		progress:=dot_vec3(eye-anchor,desired-anchor)/len2_vec3(desired-anchor)
		if progress>t+0.000001 || len_vec3(eye-expected)>0.001 || !world_point_free(eye,MOVEMENT_CAMERA.clearance) { failures+=1 }
		// The same traversal just outside the clearance corner must stay exact.
		sum=2*edge+0.005
		c.pos=b.center+box_unrot(b,{sx*start_x,sy*(sum-start_x),-1.81})
		desired=b.center+box_unrot(b,{sx*(sum-end_y),sy*end_y,anchor.z-b.center.z})
		if camera_safe_eye(c,desired)!=desired { control_failures+=1 }
		cases+=1
	} } } } }
	fmt.printf("[Camera corner clearance] cases=%d missed_or_inexact=%d control_failures=%d\n",cases,failures,control_failures)
	expect(cases==768 && failures==0,"camera corrections stop at grazing rotated-box clearance even when both endpoints and spaced samples are free")
	expect(control_failures==0,"camera corrections outside the corner clearance retain their exact intended position")
}

test_camera_box_intervals :: proc() {
	// Independently specified slab contacts, including the asymmetric lower Z
	// tolerance. Non-default padding catches accidental symmetric expansion.
	Case :: struct { from,to:vec3, hit:bool, enter,leave:f32 }
	cases:=[10]Case{
		{{-2,0,0},{2,0,0},true,0.2,0.8},
		{{2,0,0},{-2,0,0},true,0.2,0.8},
		{{0,0,-2},{0,0,2},true,0.2375,0.8},
		{{0,0,2},{0,0,-2},true,0.2,0.7625},
		{{-2,1.3,0},{2,1.3,0},false,0,0},
		{{0,0,0},{0,0,0},true,0,1},
		{{2,0,0},{2,0,0},false,0,0},
		{{-3,0,0},{-2,0,0},false,0,0},
		{{2,0,0},{3,0,0},false,0,0},
		{{0,0,0},{2,0,0},true,0,0.6},
	}
	failures:int
	for orientation in 0..<16 {
		b:=World_Box{center={-3,4,7},half={1,1,1},yaw=f32(orientation)*math.PI/8}
		for c in cases {
			from:=b.center+box_unrot(&b,c.from); to:=b.center+box_unrot(&b,c.to)
			enter,leave,hit:=camera_box_interval(&b,from,to,0.2)
			if hit!=c.hit || (hit && (abs(enter-c.enter)>0.000002 || abs(leave-c.leave)>0.000002)) { failures+=1 }
		}
	}
	expect(failures==0,"camera box intervals handle rotated parallel stationary reversed and vertical paths with occupancy-matched padding")
}
