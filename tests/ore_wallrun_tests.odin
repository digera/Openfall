package main

import "core:math"

movement_ore_world: Tower_World

test_ore_wallrun :: proc() {
	test_map()
	movement_ore_world={count=1}
	t:=&movement_ore_world.towers[0]
	t^={pylon_id=0,max_count=3,live_count=1,node_radius=0.5,stack_step=2,core_height=5,design_height=5}
	t.nodes[2]={id=3,hp=NODE_HP,max_hp=NODE_HP,alive=true}
	g_towers=&movement_ore_world
	defer g_towers=nil
	from:=vec3{0.8,0,4}; blocked:=vec3{0.769,0,4}
	assert(world_point_free(from,CHARACTER_RADIUS_M,true) && !world_point_free(blocked,CHARACTER_RADIUS_M,true),"ore fixture must cross the exposed core")
	_,_,node_hit:=tower_node_at_point(t,blocked,CHARACTER_RADIUS_M)
	assert(!node_hit && tower_core_exposed(t),"ore fixture must hit the core without touching the surviving sphere")
	n:=world_surface_normal(from,blocked,CHARACTER_RADIUS_M,true)
	expect(n.x>0.999 && abs(n.y)<0.001 && abs(n.z)<0.001,"vertical ore-core contact uses the cylinder normal rather than a nearby unhit node")
	c:=runner(); c.pos={0.934,-0.1,3.19}; c.vel={-0.2,8,0}
	before:=wallrun_speed(c.vel)
	simulate_character_step(&c,{move_fwd=1,yaw=math.PI/2},SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.surface==0 && wallrun_speed(c.vel)>=before && !simulate_character_blocked(c.pos),"airborne grazing entry can attach to a clear exposed ore core without losing speed")
	attached:=c
	t.nodes[2].alive=false; t.live_count=0; tower_recompute(t)
	input:=Input_State{move_fwd=1,yaw=math.atan2(c.vel.y,c.vel.x)}
	before_pos:=c.pos; before_speed:=wallrun_speed(c.vel)
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.grace_ticks==WALLRUN.grace_ticks && c.wallrun.lock_ticks>0 && !c.on_ground && wallrun_speed(c.vel)>=before_speed-0.005 && len_vec3(c.pos-before_pos)<len_vec3(c.vel)*SIMULATION_DT+0.002,"destroying contacted ore releases smoothly with speed and grace intact")
	input.jump=true
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.z>0 && dot_vec3(c.vel,attached.wallrun.normal)>1,"destroyed ore still supplies an outward jump during departure grace")
	instant:=attached
	simulate_character_step(&instant,input,SIMULATION_DT)
	expect(!instant.wallrun.active && instant.wallrun.grace_ticks==0 && instant.vel.z>0 && dot_vec3(instant.vel,attached.wallrun.normal)>1,"jump on the ore destruction tick retains the last valid contact")
	t.nodes[2].alive=true; t.live_count=1; tower_recompute(t)
	c.pos=attached.pos; c.vel=attached.vel-attached.wallrun.normal*2; input.jump=false
	eligible:=c; eligible.wallrun.lock_ticks=0
	simulate_character_step(&eligible,input,SIMULATION_DT)
	assert(eligible.wallrun.active,"restored-face fixture must be eligible without lockout")
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.lock_ticks>0,"restored ore cannot immediately regrab the departed face")
	c.pos={-attached.pos.x,-attached.pos.y,attached.pos.z}; c.vel={-attached.vel.x,-attached.vel.y,0}
	c.vel-=norm_vec3(vec3{c.pos.x,c.pos.y,0})*2
	input.yaw=math.atan2(c.vel.y,c.vel.x)
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.lock_ticks>0 && dot_vec3(c.wallrun.normal,attached.wallrun.normal)< -0.9,"opposite ore face remains eligible during departed-face lockout")
	angles:=[4]f32{0,0.37,math.PI/2,-1.1}
	heights:=[4]f32{2.8,3.9,4.1,4.9}
	for angle in angles { for height in heights {
		normal:=vec3{math.cos(angle),math.sin(angle),0}
		p:=normal*0.769+vec3{0,0,height}
		n=world_surface_normal(normal*0.8+vec3{0,0,height},p,CHARACTER_RADIUS_M,true)
		expect(dot_vec3(n,normal)>0.999 && abs(n.z)<0.001,"core contact normal remains vertical across height and world orientation")
	} }
	// A real exposed node contact must keep its sloping sphere normal.
	t.node_radius=1; t.design_height=6; tower_recompute(t)
	center:=tower_node_world_pos(t,2)
	normal:=norm_vec3(vec3{1,0,0.5})
	n=world_surface_normal(center+normal*1.25,center+normal*1.219,CHARACTER_RADIUS_M,true)
	expect(dot_vec3(n,normal)>0.999 && n.z>WALLRUN.max_normal_z,"actual sloped ore contact keeps its sphere normal and wall-run slope rejection")
}
