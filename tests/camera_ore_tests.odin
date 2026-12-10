package main

import "core:math"
import "core:fmt"

test_camera_ore_clearance :: proc() {
	test_camera_ore_occupancy()
	test_map(); world_solid_boxes[0].center={190,190,5}
	world:=Tower_World{count=1}; g_towers=&world
	defer g_towers=nil
	depths:=[4]f32{0.00002,0.0001,0.0005,0.002}
	offsets:=[3]f32{0,0.013,0.027}; directions:=[2]f32{-1,1}
	bases:=[3]vec3{{0,0,0},{60,70,0},{130,-90,4}}
	cases,failures,controls,removed:int
	max_contact_error:f32
	for base in bases { for kind in 0..<2 { for orientation in 0..<16 { for direction in directions { for depth in depths { for offset in offsets {
		t:=&world.towers[0]
		a:=f32(orientation)*math.PI/8
		t^={base=base,yaw=a,spiral_radius=0.26,pylon_id=0,max_count=3,live_count=kind==0 ? 1 : 3,node_radius=0.5,stack_step=2,core_height=5,design_height=5}
		for i in 0..<3 { t.nodes[i]={id=Node_ID(i+1),alive=kind==1 || i==2,hp=NODE_HP,max_hp=NODE_HP} }
		center:=kind==0 ? base+vec3{0,0,2} : tower_node_world_pos(t,2)
		radius:=(kind==0 ? CORE_RADIUS : t.node_radius)+MOVEMENT_CAMERA.clearance
		n:=vec3{math.cos(a),math.sin(a),0}; tangent:=vec3{-n.y,n.x,0}*direction
		start:f32=0.95+offset; end:f32=0.73
		anchor:=center+n*(radius-depth)-tangent*start
		c:=runner(); c.pos=anchor-character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
		assert(!simulate_character_blocked(c.pos),"ore camera fixture must start with a clear body")
		anchor=c.pos+character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
		desired:=center+n*(radius-depth)+tangent*end
		assert(world_point_free(anchor,MOVEMENT_CAMERA.clearance) && world_point_free(desired,MOVEMENT_CAMERA.clearance))
		distance:=start-math.sqrt(radius*radius-(radius-depth)*(radius-depth))
		expected:=anchor+tangent*distance
		// At distant world coordinates a few micrometres of f32 rounding can
		// move a grazing contact by a millimetre along the tangent. Locate the
		// first actual occupancy near the ideal chord with 25 um samples;
		// this oracle is independent of the production analytic intervals.
		found:bool
		for sample in 0..=480 {
			p:=anchor+(desired-anchor)*((distance-0.006+f32(sample)*0.000025)/(start+end))
			if !world_point_free(p,MOVEMENT_CAMERA.clearance) { expected=p; found=true; break }
		}
		assert(found,"dense grazing oracle must find the realized ore intersection")
		eye:=camera_safe_eye(c,desired)
		error:=len_vec3(eye-expected); max_contact_error=max(max_contact_error,error)
		// The 20 um stress intersection at x=130 is only about one world
		// coordinate ULP deep: occupancy toggles across neighbouring grid
		// cells, making its first blocked point ambiguous along the tangent.
		// Keep that precision stress case, with an explicit 4 mm contact
		// tolerance; every other case must resolve within 1 mm. All returned
		// eyes must still be free under the actual occupancy function.
		tolerance:f32=base.x==130 && depth<0.00005 ? 0.004 : 0.001
		if error>tolerance || !world_point_free(eye,MOVEMENT_CAMERA.clearance) { failures+=1 }
		live:=t.live_count; t.live_count=0
		if camera_safe_eye(c,desired)!=desired { removed+=1 }
		t.live_count=live
		c.pos+=n*(depth+0.005); desired+=n*(depth+0.005)
		if camera_safe_eye(c,desired)!=desired { controls+=1 }
		cases+=1
	} } } } } }
	fmt.printf("[Camera ore clearance] cases=%d missed_or_inexact=%d control_failures=%d destroyed_failures=%d max_contact_error=%.7f\n",cases,failures,controls,removed,max_contact_error)
	expect(cases==2304 && failures==0,"camera corrections retain clearance through grazing exposed cores and surviving ore spheres")
	expect(controls==0,"camera corrections outside curved ore clearance retain their exact intended position")
	expect(removed==0,"destroyed ore immediately stops obstructing camera corrections")
}

test_camera_ore_occupancy :: proc() {
	test_map(); world_solid_boxes[0].center={190,190,5}
	world:=Tower_World{count=1}; g_towers=&world
	defer g_towers=nil
	t:=&world.towers[0]
	t^={max_count=3,live_count=1,node_radius=0.5,stack_step=2,core_height=5,design_height=5}
	t.nodes[2]={id=3,alive=true}
	pad:=MOVEMENT_CAMERA.clearance
	a,b,hit:=camera_ore_interval(&world,{0,0,-1},{0,0,6},pad)
	expect(hit && abs(a-(1-pad)/7)<0.000001 && abs(b-(6+pad)/7)<0.000001,"camera ore intervals include padded core caps on vertical paths")
	t.core_height=4.6
	a,b,hit=camera_ore_interval(&world,{0,0,6},{0,0,4.5},pad)
	expect(hit && abs(a-(6-(4.6+pad))/1.5)<0.000001 && b==1,"camera ore intervals clip surviving spheres to the same tower bound as point occupancy")
	t.core_height=5; t.live_count=3
	for i in 0..<3 { t.nodes[i]={id=Node_ID(i+1),alive=true} }
	_,_,hit=camera_ore_interval(&world,{-0.2,0,1.5},{0.2,0,1.5},pad)
	expect(!hit,"camera ore intervals leave the hidden core absent between live shell nodes")
	t.max_count=4; t.core_height=7
	_,_,hit=camera_ore_interval(&world,{-1,0,6.5},{1,0,6.5},pad)
	expect(!hit,"camera ore intervals ignore destroyed node slots without closing their gaps")
	t.max_count=3; t.core_height=5; t.live_count=1
	for i in 0..<2 { t.nodes[i].alive=false }
	c:=runner(); c.pos={-2,0,2}; c.pos-=character_collision_sample(CHARACTER_COLLISION_SAMPLES[3],character_height(c))
	desired:=vec3{2,0,2}
	box_positions:=[2]f32{-0.8,0.8}
	for x in box_positions {
		world_solid_boxes[0]={center={x,0,2},half={0.1,1,2}}
		eye:=camera_safe_eye(c,desired)
		expected_x:=min(x-0.1-pad,-CORE_RADIUS-pad)
		expect(abs(eye.x-expected_x)<0.001 && world_point_free(eye,pad),"camera correction stops at the nearer static wall or exposed ore core")
	}
}
