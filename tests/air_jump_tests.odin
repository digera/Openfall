package main

AIR_JUMP_TESTS :: #config(AIR_JUMP_TESTS,false)

test_air_jumps :: proc() {
	test_map(); world_solid_boxes[0].center={190,190,5}
	c:=runner(); c.pos={0,0,6}; c.vel={12,0,-3}
	simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(c.hop.air_jumps_used==1 && c.hop.buffer_ticks==0 && c.vel==vec3{12,0,AIR_JUMP.up_speed},"fresh airborne press spends one jump and preserves horizontal momentum")
	for _ in 0..<5 { simulate_character_step(&c,{jump=true},SIMULATION_DT) }
	expect(c.hop.air_jumps_used==1 && c.vel.z<AIR_JUMP.up_speed,"holding jump cannot repeat an air jump")
	simulate_character_step(&c,{},SIMULATION_DT)
	before:=c.vel.z; simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(c.hop.air_jumps_used==AIR_JUMP.max_jumps && c.vel.z<before && c.hop.buffer_ticks>0,"exhausted air jumps keep ordinary contact buffering without another boost")
	c=runner(); c.pos={0,0,6}; c.vel={18,0,15}
	simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(c.vel.x==18 && c.vel.z>14 && c.hop.air_jumps_used==1,"air jump does not reduce an existing upward launch")
	c=runner(); c.pos={0,0,0}; c.vel={12,0,0}; c.on_ground=true; c.hop.air_jumps_used=AIR_JUMP.max_jumps
	simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(!c.on_ground && c.vel.z==CHARACTER_JUMP_VELOCITY && c.hop.air_jumps_used==0,"ground jump takes priority and recharges the extra jump")
	c=runner(); c.pos={0,0,0.01}; c.vel={14,0,-3}; c.hop.air_jumps_used=AIR_JUMP.max_jumps
	simulate_character_step(&c,{jump=true,crouch=true},SIMULATION_DT)
	expect(!c.on_ground && c.vel.z==CHARACTER_JUMP_VELOCITY && c.vel.x==14 && c.hop.air_jumps_used==0,"exhausted-air landing press remains a momentum-preserving buffered ground hop")
	test_map(); c=runner(); c.hop.air_jumps_used=AIR_JUMP.max_jumps
	simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
	expect(c.wallrun.active && c.hop.air_jumps_used==0,"new wall entry recharges the air-jump budget")
	normal:=c.wallrun.normal
	simulate_character_step(&c,{move_fwd=1,yaw=0,jump=true},SIMULATION_DT)
	expect(!c.wallrun.active && dot_vec3(c.vel,normal)>1 && c.vel.z>AIR_JUMP.up_speed && c.hop.air_jumps_used==0,"wall jump wins over air jump and leaves the extra jump available")
	test_map(); c=runner()
	simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
	normal=c.wallrun.normal; world_solid_boxes[0].center.y=-20
	simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
	assert(c.wallrun.grace_ticks>0)
	simulate_character_step(&c,{move_fwd=1,yaw=0,jump=true},SIMULATION_DT)
	expect(dot_vec3(c.vel,normal)>1 && c.vel.z>AIR_JUMP.up_speed && c.hop.air_jumps_used==0,"wall grace jump also takes priority over the available air jump")
	test_map(); world_solid_boxes[0].center={190,190,5}
	c=runner(); c.pos={0,0,6}; c.vel={12,0,-1}
	world:=&movement_wire_world; world^={}; world.local_entity_id=1
	client_prediction_reconcile(&world.prediction,0,c)
	ack:Character_State
	for tick in 1..=12 {
		input:=Input_State{jump=(tick>=3 && tick<=5) || tick==8}
		simulate_character_step(&c,input,SIMULATION_DT)
		client_prediction_step(&world.prediction,u32(tick),input)
		if tick==2 { ack=c }
	}
	packet:=movement_test_snapshot(ack,2); bytes:[MAX_PACKET_SIZE]u8
	nbytes:=serialize_server_snapshot(&packet,bytes[:]); decoded,ok:=deserialize_server_snapshot(bytes[:nbytes]); assert(ok)
	world.local_time=12*f64(SIMULATION_DT)
	client_world_apply_snapshot(world,&decoded); client_world_apply_snapshot(world,&decoded)
	p:=world.prediction.predicted_char
	expect(p.pos==c.pos && p.vel==c.vel && p.hop==c.hop && p.hop.air_jumps_used==1,"delayed and duplicate snapshots replay the air-jump budget exactly")
	packet=movement_test_snapshot(c,12); nbytes=serialize_server_snapshot(&packet,bytes[:]); decoded,ok=deserialize_server_snapshot(bytes[:nbytes])
	expect(ok && decoded.local_hop==c.hop && SNAPSHOT_WORST_BYTES<=MAX_PACKET_SIZE,"spent air jumps round-trip in snapshots within the packet budget")
	bytes[0]=PROTOCOL_VERSION-1; _,ok=deserialize_server_snapshot(bytes[:nbytes])
	expect(!ok,"older protocol versions cannot misread the expanded jump state")
}
