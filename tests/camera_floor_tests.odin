package main

import "core:math"
import "core:fmt"

test_camera_floor_clearance :: proc() {
	test_camera_floor_union_chain()
	test_map(); world_solid_boxes[0].center={190,190,5}
	gaps:=[4]f32{0.0002,0.001,0.005,0.02}
	offsets:=[3]f32{0,0.013,0.027}; directions:=[2]f32{-1,1}
	cases,failures,controls:int
	for order in 0..<2 { for orientation in 0..<16 { for direction in directions { for gap in gaps { for offset in offsets {
		for &b in world_floor_boxes { b={center={190,190,10},half={1,1,10}} }
		a:=f32(orientation)*math.PI/8; n:=vec3{math.cos(a),math.sin(a),0}
		edge:=MOVEMENT_CAMERA.clearance-gap*0.5
		center:=(2-edge)*0.5; half:=(2+edge)*0.5
		left:=order==0 ? 0 : NUM_FLOOR_BOXES-1; right:=NUM_FLOOR_BOXES-1-left
		world_floor_boxes[left]={center=-n*center+vec3{0,0,10},half={half,2,10},yaw=a}
		world_floor_boxes[right]={center=n*center+vec3{0,0,10},half={half,2,10},yaw=a}
		anchor:=-n*direction*(0.95+offset)+vec3{0,0,2}
		c:=runner(); c.pos=anchor-character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
		assert(!simulate_character_blocked(c.pos),"floor camera fixture must start with a clear body")
		desired:=n*direction*0.73+vec3{0,0,2}
		assert(world_point_free(anchor,MOVEMENT_CAMERA.clearance) && world_point_free(desired,MOVEMENT_CAMERA.clearance))
		expected:=-n*direction*gap*0.5+vec3{0,0,2}
		eye:=camera_safe_eye(c,desired)
		if len_vec3(eye-expected)>0.001 || !world_point_free(eye,MOVEMENT_CAMERA.clearance) { failures+=1 }
		// A third walkable volume bridges the gap. Its array position is
		// deliberately between the other boxes to exercise transitive union.
		world_floor_boxes[NUM_FLOOR_BOXES/2]={center={0,0,10},half={0.25,2,10},yaw=a}
		if camera_safe_eye(c,desired)!=desired { controls+=1 }
		cases+=1
	} } } } }
	fmt.printf("[Camera floor clearance] cases=%d missed_or_inexact=%d bridge_failures=%d\n",cases,failures,controls)
	expect(cases==768 && failures==0,"camera corrections stop before short gaps in the padded walkable floor union")
	expect(controls==0,"camera corrections remain exact across transitively overlapping floor volumes in either array order")
}

test_camera_floor_union_chain :: proc() {
	test_map(); world_solid_boxes[0].center={190,190,5}
	// All eleven intervals are needed, in the least helpful array order.
	for i in 0..<NUM_FLOOR_BOXES {
		world_floor_boxes[NUM_FLOOR_BOXES-1-i]={center={f32(i)+0.55,0,10},half={0.6,2,10}}
	}
	c:=runner(); c.pos={0.4,0,2}; c.pos-=character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
	desired:=vec3{10.7,0,2}
	expect(camera_safe_eye(c,desired)==desired,"camera floor coverage connects all eleven reverse-ordered overlapping intervals")
	world_floor_boxes[0].center.x+=0.15
	eye:=camera_safe_eye(c,desired)
	expect(abs(eye.x-10.1)<0.001 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"camera floor coverage stops at the first gap after a long connected union")
	world:=Tower_World{count=1}; g_towers=&world
	defer g_towers=nil
	t:=&world.towers[0]
	t^={base={2,0,0},max_count=3,live_count=1,node_radius=0.5,stack_step=2,core_height=5,design_height=5}
	t.nodes[2]={id=3,alive=true}
	eye=camera_safe_eye(c,desired)
	expect(abs(eye.x-1.4)<0.001 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"camera clearance chooses an ore intersection before a later floor gap")
	t.base.x=10.9
	eye=camera_safe_eye(c,desired)
	expect(abs(eye.x-10.1)<0.001 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"camera clearance chooses a floor gap before later ore occupancy")
}
