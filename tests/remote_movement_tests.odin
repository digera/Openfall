package main

remote_movement_deliver :: proc(world: ^Client_World, c: Character_State, tick: u32) {
	p:=movement_test_snapshot(c,tick); p.entities[0].id=2
	buf:[MAX_PACKET_SIZE]u8
	n:=serialize_server_snapshot(&p,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:n])
	assert(ok,"remote movement fixture must decode")
	client_world_apply_snapshot(world,&decoded)
}

test_remote_movement :: proc() {
	test_map(); world_solid_boxes[0]={center={5,0,1.6},half={2,2,0.3}}
	world:=&movement_wire_world; world^={}; world.local_entity_id=1
	c:=runner(); c.pos={6.9,0,0}; c.on_ground=true; c.slide.crouched=true; c.vel={}
	remote_movement_deliver(world,c,10)
	c.pos.x=7.5; c.slide.crouched=false
	remote_movement_deliver(world,c,12)
	r:=&world.remote_entities[2]
	remote_entity_interpolate(r,11)
	expect(r.display_state.slide.crouched && !simulate_character_blocked(r.display_state.pos,character_height(r.display_state)),"remote stays crouched while interpolated position is still under the roof")
	remote_entity_interpolate(r,12)
	expect(!r.display_state.slide.crouched && r.display_state.pos==c.pos,"remote stands at the clear authoritative endpoint")
	c.pos={5,0,0}; c.slide.crouched=true
	remote_movement_deliver(world,c,11)
	remote_entity_interpolate(r,12)
	expect(r.display_state.pos.x==7.5 && !r.display_state.slide.crouched,"late old crouch snapshot cannot rewind the remote stance")
	c.pos={2.5,0,0}; c.slide.crouched=false; remote_movement_deliver(world,c,20)
	c.pos.x=2.9; c.slide.crouched=true; remote_movement_deliver(world,c,22)
	remote_entity_interpolate(r,21)
	expect(r.display_state.slide.crouched && !simulate_character_blocked(r.display_state.pos,character_height(r.display_state)),"remote ducks early enough when interpolating into low cover")

	// A lost wall-contact snapshot must not let straight-line extrapolation
	// cross a thin wall and appear free on its far side.
	test_map(); world_solid_boxes[0]={center={0,0,5},half={0.01,10,5}}
	world^={}; world.local_entity_id=1
	c=runner(); c.pos={-1.2,0,2}; c.vel={30,0,0}
	remote_movement_deliver(world,c,30); remote_movement_deliver(world,c,32)
	remote_entity_interpolate(r,38)
	expect(r.display_state.pos.x<0 && r.display_state.pos.x>c.pos.x && !simulate_character_blocked(r.display_state.pos),"remote snapshot gap stops at thin wall instead of crossing it")
	expect(r.states[0].pos==c.pos && r.states[0].vel==c.vel,"remote collision presentation does not change authoritative snapshot")
	stopped:=r.display_state.pos
	remote_entity_interpolate(r,50)
	expect(r.display_state.pos==stopped,"remote freezes at extrapolation limit during a long outage")
	c.pos={-0.6,1,2}; c.vel={0,10,0}
	remote_movement_deliver(world,c,51); remote_entity_interpolate(r,51)
	expect(r.display_state.pos==c.pos,"remote resumes at fresh authoritative wall-contact snapshot")

	stances:=[2]bool{false,true}
	for crouched in stances {
		test_map(); world_solid_boxes[0]={center={0,0,2},half={10,10,0.01}}
		world^={}; world.local_entity_id=1
		c=runner(); c.pos={0,0,3}; c.vel={0,0,-30}; c.slide.crouched=crouched
		remote_movement_deliver(world,c,60); remote_movement_deliver(world,c,62)
		remote_entity_interpolate(r,68)
		expect(r.display_state.pos.z>2 && r.display_state.pos.z<3 && !simulate_character_blocked(r.display_state.pos,character_height(r.display_state)),"remote falling through packet gap cannot skip thin landing surface")
	}
	test_map(); world_solid_boxes[0]={center={0,0,5},half={10,10,0.01}}
	world^={}; world.local_entity_id=1
	c=runner(); c.pos={0,0,2}; c.vel={0,0,30}
	remote_movement_deliver(world,c,70); remote_movement_deliver(world,c,72)
	remote_entity_interpolate(r,78)
	expect(r.display_state.pos.z>2 && r.display_state.pos.z<4 && !simulate_character_blocked(r.display_state.pos),"remote upward gap cannot clip its head through a ceiling")
	test_map(); world^={}; world.local_entity_id=1
	c=runner(); c.pos={0,0,5}; c.vel={10,3,2}
	remote_movement_deliver(world,c,80); remote_movement_deliver(world,c,82)
	remote_entity_interpolate(r,85)
	expect(len_vec3(r.display_state.pos-(c.pos+c.vel*0.05))<0.00001,"remote free flight retains expected constant-velocity presentation")
	c.dead=true; remote_movement_deliver(world,c,86); remote_entity_interpolate(r,92)
	expect(r.display_state.pos==c.pos,"dead remote bodies never extrapolate")

	angles:=[3]f32{0,0.5235988,1.1}
	for angle in angles {
		test_map(); world_solid_boxes[0]={center={0,0,3},half={1,1,3},yaw=angle}
		box:=&world_solid_boxes[0]
		world^={}; world.local_entity_id=1
		c=runner(); c.pos=box_unrot(box,{1.7,0.4,2}); c.vel=box_unrot(box,{0,10,0})
		remote_movement_deliver(world,c,100)
		c.pos=box_unrot(box,{0.4,1.7,2}); c.vel=box_unrot(box,{-10,0,0})
		remote_movement_deliver(world,c,112)
		previous:=r.states[1].pos
		clear,continuous:=true,true
		for frame in 0..=60 {
			remote_entity_interpolate(r,100+12*f64(frame)/60)
			clear=clear && !simulate_character_blocked(r.display_state.pos)
			continuous=continuous && len_vec3(r.display_state.pos-previous)<0.06
			previous=r.display_state.pos
		}
		expect(clear,"remote interpolation follows a clear path around rotated outside corners")
		expect(continuous,"remote corner interpolation reaches the endpoint without a position snap")
		expect(r.display_state.pos==r.states[0].pos,"remote corner interpolation preserves exact newer endpoint")
	}
	test_map(); world_solid_boxes[0]={center={0,0,3},half={1,1,3}}
	world^={}; world.local_entity_id=1
	c=runner(); c.pos={1.7,0.4,2}; c.vel={}
	remote_movement_deliver(world,c,120)
	c.pos={0.4,1.7,2}; remote_movement_deliver(world,c,132)
	remote_entity_interpolate(r,126)
	expect(!simulate_character_blocked(r.display_state.pos) && len_vec3(r.display_state.pos-vec3{1.7,1.7,2})<0.001,"remote stopped endpoint still permits a verified clear corner bend")
	test_map(); world_solid_boxes[0]={center={0,0,3},half={0.01,20,3}}
	world^={}; world.local_entity_id=1
	c=runner(); c.pos={-1,0,2}; c.vel={}
	remote_movement_deliver(world,c,140)
	c.pos={1,0,2}; remote_movement_deliver(world,c,152)
	remote_entity_interpolate(r,150)
	expect(r.display_state.pos.x<0 && !simulate_character_blocked(r.display_state.pos),"unexplained remote crossing never invents a route through a solid wall")
	test_map(); world^={}; world.local_entity_id=1
	c=runner(); c.pos={0,0,2}; c.vel={10,0,0}; remote_movement_deliver(world,c,160)
	c.pos={1,0,3}; remote_movement_deliver(world,c,172)
	remote_entity_interpolate(r,166)
	expect(r.display_state.pos==vec3{0.5,0,2.5},"clear remote interpolation retains exact original linear motion")

	test_map(); world^={}; world.local_entity_id=1
	c=runner(); c.pos={0,0,0}; c.vel={}; c.dead=true
	remote_movement_deliver(world,c,180)
	c.dead=false; c.pos={12,0,0}; remote_movement_deliver(world,c,182)
	remote_entity_interpolate(r,181)
	expect(r.count==1 && !r.display_state.dead && r.display_state.pos==c.pos,"remote respawn starts a new interpolation history at spawn")
	c.dead=true; c.pos={0,0,0}; remote_movement_deliver(world,c,181)
	remote_entity_interpolate(r,181)
	expect(r.count==1 && !r.display_state.dead && r.display_state.pos.x==12,"late pre-respawn snapshot cannot restore the departed body")
	c.dead=false; c.pos={12.2,0,0}; c.vel={6,0,0}; remote_movement_deliver(world,c,184)
	remote_entity_interpolate(r,183)
	expect(r.count==2 && abs(r.display_state.pos.x-12.1)<0.001,"remote movement resumes interpolation immediately after respawn")
	c.pos={24,0,0}; remote_movement_deliver(world,c,186); remote_entity_interpolate(r,185)
	expect(r.count==1 && r.display_state.pos==c.pos,"remote Blink or round reset cannot sweep across the old path")
	c.pos.z=12; remote_movement_deliver(world,c,188); remote_entity_interpolate(r,187)
	expect(r.count==1 && r.display_state.pos==c.pos,"remote vertical teleport also resets interpolation history")

	world^={}; world.local_entity_id=1
	c=runner(); c.pos={0,0,20}; c.vel={30,0,20}; remote_movement_deliver(world,c,200)
	c.pos+=c.vel*(2*SIMULATION_DT); remote_movement_deliver(world,c,202)
	expect(r.count==2,"legitimate horizontal and upward speed caps do not trigger a teleport reset")
	c.vel={30,0,-50}; c.pos+=c.vel*(24*SIMULATION_DT); remote_movement_deliver(world,c,226)
	expect(r.count==3,"long packet gap and fast fall retain valid remote movement history")
}
