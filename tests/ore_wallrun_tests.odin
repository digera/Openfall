package main

import "core:math"
import "core:fmt"

movement_ore_world: Tower_World

test_ore_fast_course :: proc() {
	test_map(); wallrun_course_init()
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	g_towers=&movement_ore_world
	defer g_towers=nil
	c:=runner(); c.pos=WALLRUN_ORE_SPAWN; c.vel={}; c.on_ground=true
	attached_ticks,entries:int
	previous,launched:bool
	last_normal:vec3
	for tick in 1..=180 {
		input:=Input_State{move_fwd=1,sprint=true,yaw=c.wallrun.active ? math.atan2(c.vel.y,c.vel.x) : math.PI/2+0.1,jump=c.wallrun.active && c.wallrun.ticks>=24}
		simulate_character_step(&c,input_quantize(input),SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos),"fast course hull must stay clear")
		if c.wallrun.active {
			attached_ticks+=1; last_normal=c.wallrun.normal
			if !previous { entries+=1 }
			assert(abs(wallrun_speed(c.vel)-CHARACTER_MAX_SPEED)<0.01,"fast fixture must retain capped entry speed")
		}
		if previous && !c.wallrun.active { launched=c.vel.z>0 && dot_vec3(c.vel,last_normal)>1 }
		previous=c.wallrun.active
	}
	fmt.printf("[Ore fast course] entries=%d wall_ticks=%d outward_jump=%v\n",entries,attached_ticks,launched)
	expect(entries==1 && attached_ticks>=24 && launched,"fast course platform approach circles the core and jumps outward at capped speed")
}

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
	expect(c.wallrun.active && c.wallrun.surface==u8(NUM_SOLID_BOXES+1) && wallrun_speed(c.vel)>=before && !simulate_character_blocked(c.pos),"airborne grazing entry can attach to a clear exposed ore core without losing speed")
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
	test_ore_course()
	test_ore_curve_matrix()
	test_ore_swept_entry()
	test_ore_static_seams()
	test_ore_static_seams(true)
	test_ore_seam_course()
	test_ore_seam_course(true)
	test_ore_seam_gap()
	test_ore_substep_input()
	test_ore_substep_input(true)
	test_ore_snapshot_destruction()
	test_ore_wall_identity()
	test_ore_physical_chains()
}

test_ore_swept_entry :: proc() {
	test_map(); wallrun_course_init()
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	g_towers=&movement_ore_world
	speeds:=[3]f32{18,24,30}
	gaps:=[3]f32{0.15,0.18,0.22}
	approaches:=[3]f32{0.65,0.8,0.9}
	directions:=[2]f32{1,-1}
	cases,failures,buffered_failures:int
	for speed in speeds { for gap in gaps { for approach in approaches { for direction in directions { for angle_index in 0..<16 {
		angle:=f32(angle_index)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}
		tangent:=vec3{-n.y,n.x,0}*direction
		offset_x:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		c:=runner(); c.pos=movement_ore_world.towers[0].base+n*(CORE_RADIUS+CHARACTER_RADIUS_M+gap)+vec3{offset_x,0,3.19}
		c.vel=(tangent*math.sqrt(1-approach*approach)-n*approach)*speed
		if !simulate_character_blocked(c.pos+c.vel*SIMULATION_DT) { continue }
		input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(c.vel.y,c.vel.x)})
		probe:=c
		assert(!simulate_character_blocked(c.pos) && !wallrun_try_contact(&probe,input,SIMULATION_DT),"swept ore fixture must start clear and outside ordinary attachment reach")
		buffered:=c; buffered.hop.buffer_ticks=2
		simulate_character_step(&buffered,input,SIMULATION_DT)
		if buffered.wallrun.active || buffered.wallrun.lock_ticks==0 || buffered.wallrun.grace_ticks!=0 || buffered.hop.buffer_ticks!=0 || buffered.vel.z<=0 || dot_vec3(buffered.vel,buffered.wallrun.locked_normal)<wallrun_speed(buffered.vel)*0.5 || wallrun_speed(buffered.vel)<speed-0.005 || simulate_character_blocked(buffered.pos) || wallrun_speed(buffered.pos-c.pos)>CHARACTER_MAX_SPEED*SIMULATION_DT+0.002 {
			buffered_failures+=1
		}
		failed:=false
		expected_vz:f32=0
		for tick in 0..<24 {
			before:=c.pos
			simulate_character_step(&c,input,SIMULATION_DT)
			expected_vz=max(expected_vz-wallrun_gravity(c.wallrun)*SIMULATION_DT,-WALLRUN.max_fall)
			if !c.wallrun.active || c.wallrun.ticks!=u8(tick+1) || abs(c.vel.z-expected_vz)>0.00001 || simulate_character_blocked(c.pos) || wallrun_speed(c.vel)<speed-0.005 || wallrun_speed(c.pos-before)>CHARACTER_MAX_SPEED*SIMULATION_DT+0.002 {
				if failures<16 { fmt.printf("[Ore swept failure] speed=%.1f gap=%.2f approach=%.2f direction=%.0f angle=%d tick=%d active=%v\n",speed,gap,approach,direction,angle_index,tick,c.wallrun.active) }
				failed=true; break
			}
			input.yaw=math.atan2(c.vel.y,c.vel.x); input=input_quantize(input)
		}
		cases+=1
		if failed { failures+=1 }
	} } } } }
	fmt.printf("[Ore swept entry] cases=%d failures=%d buffered_failures=%d\n",cases,failures,buffered_failures)
	expect(cases==748 && failures==0,"curved wall entry during collision subdivides the remaining travel and retains contact at high speed")
	expect(buffered_failures==0,"buffered jumps on swept ore entry launch once without following the curve or spending extra movement time")
}

test_ore_curve_matrix :: proc() {
	test_map(); wallrun_course_init()
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	g_towers=&movement_ore_world
	speeds:=[7]f32{4,6,8,12,18,24,30}
	directions:=[2]f32{1,-1}
	gaps:=[3]f32{0.01,0.06,0.12}
	cases,failures:int
	for gap in gaps { for speed in speeds { for direction in directions { for angle_index in 0..<16 {
		angle:=f32(angle_index)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}
		tangent:=vec3{-n.y,n.x,0}*direction
		c:=runner()
		offset_x:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		c.pos=movement_ore_world.towers[0].base+n*(CORE_RADIUS+CHARACTER_RADIUS_M+gap)+vec3{offset_x,0,3.19}
		c.vel=tangent*speed-n*0.2
		assert(!simulate_character_blocked(c.pos),"curve matrix must start with a clear hull")
		pace:f32
		failed:=false
		for tick in 0..<int(WALLRUN.max_ticks) {
			before:=c.pos
			probe_n,probe_surface,probe_ok:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
			probe_dot:=dot_vec3(probe_n,c.wallrun.normal)
			simulate_character_step(&c,input_quantize({move_fwd=1,yaw=math.atan2(c.vel.y,c.vel.x)}),SIMULATION_DT)
			if tick==0 { pace=wallrun_speed(c.vel) }
			distance:=wallrun_speed(c.pos-before)
			if !c.wallrun.active || c.wallrun.ticks!=u8(tick+1) || simulate_character_blocked(c.pos) || abs(wallrun_speed(c.vel)-pace)>0.005 || distance>pace*SIMULATION_DT+0.002 || distance<pace*SIMULATION_DT*0.9 {
				fmt.printf("[Ore matrix failure] gap=%.2f speed=%.1f direction=%.0f angle=%d tick=%d active=%v travel_ratio=%.3f contact=%v match=%.3f surface=%d pos=%v\n",gap,speed,direction,angle_index,tick,c.wallrun.active,distance/(pace*SIMULATION_DT),probe_ok,probe_dot,probe_surface,before)
				failed=true; break
			}
		}
		cases+=1
		if failed { failures+=1 }
	} } } }
	fmt.printf("[Ore matrix] cases=%d failures=%d\n",cases,failures)
	expect(cases==672 && failures==0,"curved wall runs keep contact, clear hulls and real travel across entry gaps from 4 to 30 m/s in both directions")
}

test_ore_wall_identity :: proc() {
	test_map(); wallrun_course_init()
	movement_ore_world={count=2}; wallrun_ore_course_init(&movement_ore_world)
	movement_ore_world.towers[1]=movement_ore_world.towers[0]
	movement_ore_world.towers[1].pylon_id=1
	movement_ore_world.towers[1].base+=vec3{0,3,0}
	g_towers=&movement_ore_world
	c:=runner(); c.pos=movement_ore_world.towers[0].base+vec3{0.934,-0.1,3.19}; c.vel={-0.2,8,0}
	input:=Input_State{move_fwd=1,yaw=math.PI/2}
	simulate_character_step(&c,input,SIMULATION_DT)
	assert(c.wallrun.active,"ore identity fixture must attach before departure")
	wallrun_leave(&c,true)
	departed:=c
	expect(c.wallrun.surface==u8(NUM_SOLID_BOXES+1) && c.wallrun.locked_surfaces==(u32(1)<<NUM_SOLID_BOXES),"departed ore keeps a stable identity disjoint from all static solid bits")
	c.pos=movement_ore_world.towers[1].base+vec3{0.934,-0.1,3.19}; c.vel={-0.2,8,0}
	eligible:=c; eligible.wallrun.lock_ticks=0
	simulate_character_step(&eligible,input,SIMULATION_DT)
	assert(eligible.wallrun.active,"second ore face must be eligible without lockout")
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.lock_ticks>0 && c.wallrun.surface==u8(NUM_SOLID_BOXES+2),"a separate ore tower can attach before the departed tower lock expires")
	expect(c.wallrun.locked_surfaces==departed.wallrun.locked_surfaces && wallrun_surface_component(c.wallrun.surface)==(u32(1)<<uint(NUM_SOLID_BOXES+1)),"new ore contact retains the departed lock while owning a separate mask bit")
	c=departed
	n:=vec3{math.cos(f32(0.3)),math.sin(f32(0.3)),0}
	forward:=vec3{-n.y,n.x,0}
	c.pos=movement_ore_world.towers[0].base+n*(CORE_RADIUS+CHARACTER_RADIUS_M+abs(n.x)*CHARACTER_RADIUS_M*0.7+0.01)+vec3{0,0,3.19}
	c.vel=forward*8-n*0.2; input.yaw=math.atan2(forward.y,forward.x)
	eligible=c; eligible.wallrun.lock_ticks=0
	simulate_character_step(&eligible,input,SIMULATION_DT)
	assert(eligible.wallrun.active,"curved same-core contact must be eligible without lockout")
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.lock_ticks>0,"a shallow turn around the same ore core cannot bypass departure lockout")
}

test_ore_snapshot_destruction :: proc() {
	previous_world:=g_towers
	defer g_towers=previous_world
	for kind in 0..<2 {
		test_map(); wallrun_course_init()
		movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
		g_towers=&movement_ore_world
		c:=runner(); c.pos=movement_ore_world.towers[0].base+vec3{0.934,-0.1,3.19}; c.vel={-0.2,8,0}
		input:=input_quantize(Input_State{move_fwd=1,yaw=math.PI/2})
		simulate_character_step(&c,input,SIMULATION_DT)
		assert(c.wallrun.active,"destruction snapshot fixture must start attached")
		world:=&movement_wire_world; world^={}; world.local_entity_id=1; world.towers=movement_ore_world
		client_prediction_reconcile(&world.prediction,1,c)
		// Mining after this movement tick removes the core in the same packet
		// as the last attached owner state. Subsequent inputs must replay with
		// the newly received collision, even though the client predicted early.
		packet:=movement_test_snapshot(c,1)
		packet.tower_count=1; packet.towers[0].tower_id=0
		tower_unpack_nodes(&movement_ore_world.towers[0],packet.towers[0].node_hp[:])
		for tick in 2..=6 {
			input.jump=kind==1 && tick==3
			g_towers=&movement_ore_world
			simulate_character_step(&c,input,SIMULATION_DT)
			g_towers=&world.towers
			client_prediction_step(&world.prediction,u32(tick),input)
		}
		buf:[MAX_PACKET_SIZE]u8
		size:=serialize_server_snapshot(&packet,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:size]); assert(ok)
		world.local_time=0.1
		client_world_apply_snapshot(world,&decoded)
		predicted:=world.prediction.predicted_char
		fmt.printf("[Ore destruction replay] kind=%d position_error=%.6f velocity_error=%.6f active=%v grace=%d\n",kind,len_vec3(predicted.pos-c.pos),len_vec3(predicted.vel-c.vel),predicted.wallrun.active,predicted.wallrun.grace_ticks)
		expect(len_vec3(predicted.pos-c.pos)<0.00001 && len_vec3(predicted.vel-c.vel)<0.00001 && predicted.wallrun==c.wallrun && predicted.hop==c.hop,"tower destruction is applied before replaying wall contact and grace jumps")
		expect(world.towers.towers[0].live_count==0 && world.towers.towers[0].core_height==0 && !simulate_character_blocked(predicted.pos),"destruction snapshot leaves the owner clear of the removed core")
	}
}

test_ore_course :: proc() {
	wallrun_course_init()
	wallrun_ore_course_init(&movement_ore_world)
	c:=runner(); c.pos=WALLRUN_ORE_SPAWN; c.vel={}; c.on_ground=true
	wall_ticks,entries:int; previous,launched:bool
	last_normal:vec3
	for tick in 1..=180 {
		input:=Input_State{move_fwd=1,sprint=true,yaw=c.wallrun.active ? math.PI/2 : math.PI/2+0.1,jump=c.wallrun.active && c.wallrun.ticks>=3}
		simulate_character_step(&c,input_quantize(input),SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos),"ore course traversal must keep the hull clear")
		if c.wallrun.active {
			wall_ticks+=1; last_normal=c.wallrun.normal
			if !previous { entries+=1 }
			assert(c.wallrun.surface==u8(NUM_SOLID_BOXES+1),"ore course must attach to ore rather than the approach platform")
		}
		if previous && !c.wallrun.active { launched=launched || (c.vel.z>0 && dot_vec3(c.vel,last_normal)>1) }
		previous=c.wallrun.active
	}
	fmt.printf("[Ore course] entries=%d wall_ticks=%d launched=%v\n",entries,wall_ticks,launched)
	expect(entries==1 && wall_ticks>=3 && launched,"playable ore approach reaches the core airborne and jumps outward")
	speeds:=[7]f32{4,6,8,12,18,24,30}
	for speed in speeds {
		c=runner(); c.pos=movement_ore_world.towers[0].base+vec3{0.934,-0.1,3.19}; c.vel={-0.2,speed,0}
		attached,clear,kept_speed:=true,true,true
		pace:f32=0
		for tick in 0..<24 {
			before:=c.pos
			was_active:=c.wallrun.active
			probe_n,probe_surface,probe_ok:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
			probe_dot:=dot_vec3(probe_n,c.wallrun.normal)
			input:=Input_State{move_fwd=1,yaw=math.atan2(c.vel.y,c.vel.x)}
			simulate_character_step(&c,input_quantize(input),SIMULATION_DT)
			if was_active && !c.wallrun.active { fmt.printf("[Ore curve exit] speed=%.1f tick=%d contact=%v surface=%d match=%.6f pos=%v\n",speed,tick,probe_ok,probe_surface,probe_dot,before) }
			if tick==0 { pace=wallrun_speed(c.vel) }
			attached=attached && c.wallrun.active
			clear=clear && !simulate_character_blocked(c.pos) && len_vec3(c.pos-before)<len_vec3(c.vel)*SIMULATION_DT+0.002
			kept_speed=kept_speed && abs(wallrun_speed(c.vel)-pace)<0.005
		}
		fmt.printf("[Ore curve] speed=%.1f attached=%v clear=%v kept_speed=%v\n",speed,attached,clear,kept_speed)
		expect(attached && clear && kept_speed,"following a curved ore core keeps contact and momentum without repositioning")
	}
}
