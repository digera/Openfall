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
}
