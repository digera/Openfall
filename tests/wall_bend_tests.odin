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
	test_wall_bend_input()
}

test_wall_bend_input :: proc() {
	bases:=[3]f32{0,0.7,-1.1}
	failures:int
	for base in bases { for kind in 0..<4 {
		test_map()
		bend:f32=(kind==0 || kind==3) ? -0.25 : 0.25
		world_solid_boxes[0]={half={10,0.5,10},yaw=base}
		world_solid_boxes[0].center=box_unrot(&world_solid_boxes[0],{-10,-0.5,10})
		world_solid_boxes[1]={half={10,0.5,10},yaw=base+bend}
		world_solid_boxes[1].center=box_unrot(&world_solid_boxes[1],{10,-0.5,10})
		forward:=vec3{math.cos(base),math.sin(base),0}; side:=vec3{-forward.y,forward.x,0}
		next_forward:=vec3{math.cos(base+bend),math.sin(base+bend),0}; next_side:=vec3{-next_forward.y,next_forward.x,0}
		c:=runner(); c.pos=forward*(-1)+side*(CHARACTER_RADIUS_M+abs(side.x)*CHARACTER_RADIUS_M*0.7+0.01)+vec3{0,0,6}
		c.vel=forward*12
		simulate_character_step(&c,{move_fwd=1,yaw=base},SIMULATION_DT)
		assert(c.wallrun.active,"input fixture must first attach to the old face")
		// Isolate the next contact sample: movement has reached the joined
		// face, while the attachment still holds its previous sample.
		c.pos=next_forward+next_side*(CHARACTER_RADIUS_M+abs(next_side.x)*CHARACTER_RADIUS_M*0.7+0.01)+vec3{0,0,6}
		wish:=forward*0.8+side*0.6
		if kind==1 { wish=forward*(-0.2)-side*math.sqrt(f32(0.96)) }
		if kind==2 { wish=forward*math.sqrt(f32(0.51))+side*0.7 }
		if kind==3 { wish=forward*(-0.3)-side*math.sqrt(f32(0.91)) }
		input:=Input_State{move_fwd=1,yaw=math.atan2(wish.y,wish.x)}
		n,id,found:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
		assert(found && id==2 && dot_vec3(n,next_side)>0.999,"input fixture must resolve the new joined face")
		if kind<2 {
			assert(dot_vec3(wish,c.wallrun.normal)<WALLRUN.leave_input && dot_vec3(wish,forward)>WALLRUN.reverse_dot,"previous contact would accept the fixture input")
			if kind==0 { assert(dot_vec3(wish,n)>WALLRUN.leave_input,"new face makes the same wish point away") }
			else { assert(dot_vec3(wish,next_forward)<WALLRUN.reverse_dot,"new tangent makes the same wish reverse") }
		} else {
			assert(dot_vec3(wish,c.wallrun.normal)>WALLRUN.leave_input || dot_vec3(wish,forward)<WALLRUN.reverse_dot,"previous contact would reject the fixture input")
			assert(dot_vec3(wish,n)<WALLRUN.leave_input && dot_vec3(wish,next_forward)>WALLRUN.reverse_dot,"new face makes the same wish sustainable")
		}
		before_pos,before_vel:=c.pos,c.vel
		jump:=c
		wallrun_tick(&jump,input,true,SIMULATION_DT)
		jump_speed:=min(wallrun_speed(before_vel)+WALLRUN.jump_boost,CHARACTER_MAX_SPEED)
		expect(!jump.wallrun.active && jump.wallrun.grace_ticks==0 && jump.pos==before_pos && abs(wallrun_speed(jump.vel)-jump_speed)<0.005 && abs(dot_vec3(jump.vel,next_side)/jump_speed-WALLRUN.jump_out)<0.005 && jump.vel.z>=WALLRUN.jump_up,"jump on a bend uses the current face before input can reject the run")
		expect(jump.wallrun.surface==2 && dot_vec3(jump.wallrun.locked_normal,next_side)>0.999 && jump.wallrun.locked_surfaces==3,"bend jump locks the current connected face rather than the previous sample")
		wallrun_tick(&c,input,false,SIMULATION_DT)
		passed:=c.pos==before_pos && dot_vec3(c.wallrun.normal,next_side)>0.999 && c.wallrun.surface==2
		if kind<2 { passed=passed && !c.wallrun.active && c.wallrun.grace_ticks==WALLRUN.grace_ticks && c.vel==before_vel }
		else { passed=passed && c.wallrun.active && c.wallrun.grace_ticks==0 && abs(wallrun_speed(c.vel)-wallrun_speed(before_vel))<0.005 && abs(dot_vec3(c.vel,n))<0.005 }
		if !passed { failures+=1; fmt.printf("[Bend input] base=%.2f kind=%d active=%v before=%v after=%v\n",base,kind,c.wallrun.active,before_vel,c.vel) }
		if kind<2 {
			wallrun_tick(&c,input,true,SIMULATION_DT)
			expect(!c.wallrun.active && c.wallrun.grace_ticks==0 && dot_vec3(c.vel,next_side)>WALLRUN.min_speed && dot_vec3(c.vel,next_forward)>WALLRUN.min_speed,"grace jump after rejecting a bend uses the current face and forward tangent")
		}
	} }
	expect(failures==0,"current wall face governs input rejection and acceptance before steering momentum")
	test_map()
	c:=runner(); c.pos={0,10,6}; c.vel={12,0,0}
	c.wallrun={active=true,normal={0,1,0},surface=1,ticks=WALLRUN.max_ticks}
	before:=c.pos
	wallrun_tick(&c,{},true,SIMULATION_DT)
	expect(!c.wallrun.active && c.pos==before && c.vel.z>=WALLRUN.jump_up && c.vel.x>0 && c.vel.y>0 && c.wallrun.grace_ticks==0,"jump keeps last contact when the wall disappears on the timeout tick even without movement input")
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
