package main

import "core:math"
import "core:fmt"

test_wall_bends :: proc() {
	bends:=[6]f32{-0.25,-0.14,-0.05,0.05,0.14,0.25}
	bases:=[3]f32{0,0.7,-1.1}
	speeds:=[3]f32{6,12,25}
	for base in bases { for speed in speeds { for bend in bends { test_wall_bend_case(base,bend,speed) } } }
	test_map(); world_solid_boxes[0]={center={0,0,3},half={1,1,3}}
	b:=&world_solid_boxes[0]
	expect(!box_contains(b,{1.18,1.18,3},CHARACTER_RADIUS_M,true) && box_contains(b,{1.14,1.14,3},CHARACTER_RADIUS_M,true),"rounded player padding distinguishes clear and colliding corner radii")
	expect(box_contains(b,{1.18,1.18,3},CHARACTER_RADIUS_M),"non-player callers retain their existing box-padding behavior")
}

test_wall_bend_case :: proc(base,bend,speed:f32) {
	test_map()
	world_solid_boxes[0]={half={10,0.5,10},yaw=base}
	world_solid_boxes[0].center=box_unrot(&world_solid_boxes[0],{-10,-0.5,10})
	world_solid_boxes[1]={half={10,0.5,10},yaw=base+bend}
	world_solid_boxes[1].center=box_unrot(&world_solid_boxes[1],{10,-0.5,10})
	forward:=vec3{math.cos(base),math.sin(base),0}
	side:=vec3{-forward.y,forward.x,0}
	c:=runner(); c.pos=forward*(-2)+side*(CHARACTER_RADIUS_M+abs(side.x)*CHARACTER_RADIUS_M*0.7+0.01)+vec3{0,0,6}
	c.vel=forward*speed-side*0.2
	attached,clear,continuous:=true,true,true
	pace:f32=0
	for tick in 0..<int(math.ceil(720/speed)) {
		before:=c.pos
		was_attached:=c.wallrun.active
		i:=Input_State{move_fwd=1,yaw=base+(dot_vec3(c.pos,forward)>0 ? bend : -0.1)}
		simulate_character_step(&c,i,SIMULATION_DT)
		if !c.wallrun.active && (was_attached || tick==0) { fmt.printf("[Bend detach] angle=%.3f tick=%d pos=%v previous=%v normal=%v vel=%v lock=%d grace=%d\n",bend,tick,c.pos,before,c.wallrun.normal,c.vel,c.wallrun.lock_ticks,c.wallrun.grace_ticks) }
		if tick==0 { pace=wallrun_speed(c.vel) }
		attached=attached && c.wallrun.active
		clear=clear && !simulate_character_blocked(c.pos)
		continuous=continuous && len_vec3(c.pos-before)<len_vec3(c.vel)*SIMULATION_DT+0.002 && abs(wallrun_speed(c.vel)-pace)<0.005
	}
	if !attached { fmt.printf("[Bend] angle=%.3f final_pos=%v velocity=%v\n",bend,c.pos,c.vel) }
	expect(attached,"shallow joined wall stays attached through inside and outside bends")
	expect(clear && continuous,"shallow wall bend preserves speed and position continuity without clipping")
	normal:=vec3{-math.sin(base+bend),math.cos(base+bend),0}
	expect(abs(dot_vec3(c.vel,normal))<0.005 && dot_vec3(c.pos,forward)>8,"sustained run follows the new shallow face tangent")
}
