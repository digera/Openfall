package main

import "core:math"

test_sliding :: proc() {
	test_map(); world_solid_boxes[0].center.y=-20
	c:=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={10,0,0}; c.hop.ground_ticks=10
	i:=Input_State{move_fwd=1,crouch=true,yaw=0}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.slide.active && c.slide.crouched,"fast grounded crouch starts slide")
	expect(wallrun_speed(c.vel)>=10,"slide entry carries and boosts speed")
	first:=wallrun_speed(c.vel)
	for _ in 0..<15 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.slide.active && wallrun_speed(c.vel)<first && wallrun_speed(c.vel)>10,"slide has gentle drag rather than walking friction")
	before:=wallrun_speed(c.vel); i.jump=true
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.on_ground && !c.slide.active && c.vel.z>0,"slide jump exits into the air")
	expect(abs(wallrun_speed(c.vel)-before)<0.001,"slide jump carries all horizontal momentum")
	i.jump=false
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.slide.crouched,"slide jump unfolds when standing clearance exists")
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={2,0,0}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.slide.crouched && !c.slide.active,"slow crouch does not generate a slide boost")
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={10,0,0}
	simulate_character_step(&c,i,SIMULATION_DT)
	i.crouch=false; simulate_character_step(&c,i,SIMULATION_DT)
	i.crouch=true; before=wallrun_speed(c.vel); simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.slide.active && wallrun_speed(c.vel)<=before,"rapid crouch toggles cannot farm boost")
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={10,0,0}
	simulate_character_step(&c,i,SIMULATION_DT)
	c.slide.ticks=SLIDE.max_ticks
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.slide.active && c.slide.crouched,"slide timeout becomes crouch while held")
	// Low tunnel: physical hull fits, standing is refused until clear.
	test_map(); world_solid_boxes[0]={center={5,0,1.6},half={2,2,0.3}}
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={12,0,0}; i={move_fwd=1,crouch=true}
	for _ in 0..<25 { simulate_character_step(&c,i,SIMULATION_DT); assert(!simulate_character_blocked(c.pos,character_height(c)),"slide hull penetrated tunnel") }
	expect(c.pos.x>3 && c.pos.x<7 && c.slide.active,"slide crosses under low obstacle")
	i.crouch=false; simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.slide.crouched && simulate_character_blocked(c.pos),"cannot stand inside low ceiling")
	for _ in 0..<120 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.pos.x>7.5 && !c.slide.crouched,"stands automatically after leaving low ceiling")
	// Landing with crouch held begins a new slide, rather than losing air speed.
	test_map(); c=runner(); c.pos={0,0,0.1}; c.vel={14,0,-3}; i={move_fwd=1,crouch=true}
	for _ in 0..<4 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.slide.active && wallrun_speed(c.vel)>=14,"crouch landing carries air momentum into slide")
	// The full transition uses the shared kernel, not direct wall-state edits.
	test_map(); c=runner(); c.pos.z=0; c.on_ground=true; c.vel={10,-0.5,0}; i={move_fwd=1,crouch=true,yaw=-0.05}
	simulate_character_step(&c,i,SIMULATION_DT)
	i.jump=true; simulate_character_step(&c,i,SIMULATION_DT)
	i.jump=false; i.crouch=false; before=wallrun_speed(c.vel)
	for _ in 0..<3 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.wallrun.active && wallrun_speed(c.vel)>=before,"slide jump flows into momentum-preserving wall run")
	s:=Slide_State{active=true,crouched=true,held=true,was_grounded=true,ticks=30,cooldown=42}
	p:=Server_Snapshot_Packet{local_slide=s,entity_count=1}
	p.entities[0].crouched=true; p.entities[0].sliding=true
	buf:[MAX_PACKET_SIZE]u8
	n:=serialize_server_snapshot(&p,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:n])
	expect(ok && decoded.local_slide==s && decoded.entities[0].crouched && decoded.entities[0].sliding,"slide timers and remote stance round-trip")
	inputs:=Client_Input_Packet{count=1}; inputs.inputs[0]=i; inputs.inputs[0].crouch=true
	n=serialize_client_input(&inputs,buf[:]); back,valid:=deserialize_client_input(buf[:n])
	expect(valid && back.inputs[0].crouch,"crouch input round-trips over network")
	roll:f32=0
	for _ in 0..<60 { roll=slide_camera_step(roll,true,SIMULATION_DT) }
	expect(roll>0.999 && roll<=1,"slide camera lowers smoothly without overshoot")
	c.dead=true; simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.slide==Slide_State{},"death clears slide and crouch state")
	test_map(); c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={14,0,0}; i={move_fwd=1,crouch=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	before=wallrun_speed(c.vel); i.crouch=false
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(abs(wallrun_speed(c.vel)-before)<0.001,"slide release grants a momentum-preserving jump window")
	expect(!projectile_hits_character({0,0,1.4},0.1,{},SLIDE.height) && projectile_hits_character({0,0,1.4},0.1,{},CHARACTER_HEIGHT_M),"projectile hit volume follows crouched height")
	past:=Body_History{}
	lag_comp_record(&past,10,{},CHARACTER_HEIGHT_M)
	lag_comp_record(&past,11,{},SLIDE.height)
	_,stood:=lag_comp_at(&past,10,{},0); _,ducked:=lag_comp_at(&past,10.5,{},0)
	expect(stood==CHARACTER_HEIGHT_M && ducked==SLIDE.height,"lag compensation keeps historical stance")
	// Replay slide entry, release and slide-jump from a delayed snapshot.
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={12,0,0}
	pred:=Client_Prediction{}; client_prediction_reconcile(&pred,0,c)
	ack:Character_State
	for tick in 1..=60 {
		inp:=input_quantize(Input_State{move_fwd=1,crouch=tick<25,jump=tick==20,yaw=0})
		simulate_character_step(&c,inp,SIMULATION_DT); client_prediction_step(&pred,u32(tick),inp)
		if tick==12 { ack=c }
	}
	p={local_slide=ack.slide}; n=serialize_server_snapshot(&p,buf[:]); decoded,ok=deserialize_server_snapshot(buf[:n]); ack.slide=decoded.local_slide
	client_prediction_reconcile(&pred,12,ack)
	expect(pred.predicted_char.pos==c.pos && pred.predicted_char.vel==c.vel && pred.predicted_char.slide==c.slide,"slide-jump replay matches authority exactly")
	// Jumping beneath the tunnel must retain the low hull until clear.
	test_map(); world_solid_boxes[0]={center={5,0,1.6},half={2,2,0.3}}
	c=runner(); c.pos={5,0,0}; c.on_ground=true; c.vel={}; c.slide.crouched=true
	i={crouch=true,jump=true}
	for _ in 0..<60 {
		simulate_character_step(&c,i,SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos,character_height(c)),"low-ceiling jump penetrated roof")
		i.jump=false
	}
	expect(c.on_ground && c.slide.crouched,"low-ceiling jump lands safely without forced standing")
	test_map(); world_solid_boxes[0]={center={0,0,1},half={2,2,1}}
	c=runner(); c.pos={0,0,2.2}; c.on_ground=true; c.vel={14,0,0}; i={move_fwd=1,crouch=true}
	for _ in 0..<15 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(!c.on_ground && !c.slide.active && c.vel.x>14,"sliding off a ledge carries speed into free fall")
	test_map(); world_solid_boxes[0].center.y=-20
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={10,0,0}
	simulate_character_step(&c,i,SIMULATION_DT); before=wallrun_speed(c.vel)
	character_apply_blast(&c,{1,0,1},5)
	expect(!c.slide.active && !c.on_ground && wallrun_speed(c.vel)>before,"external launch exits slide immediately and adds impulse")
	entities:=entity_world_init()
	shooter:=entity_spawn(&entities,{},.Alpha)
	target:=entity_spawn(&entities,{10,0,0},.Beta)
	entities.histories[target]=past
	for &s in entities.histories[target].samples { s.pos={10,0,0} }
	entities.characters[target].slide.crouched=true
	bolt:=&SPELL_DEFS[.Thunderbolt]; standing,crouched,low:Beam_State
	beam_trace(&entities,shooter,bolt,{0,0,1.4},{1,0,0},1,10,&standing)
	beam_trace(&entities,shooter,bolt,{0,0,1.4},{1,0,0},1,11,&crouched)
	beam_trace(&entities,shooter,bolt,{0,0,0.5},{1,0,0},1,11,&low)
	expect(standing.hit==target && crouched.hit==INVALID_ENTITY && low.hit==target,"rewound beam sees standing head then crouched body")
	// Releasing slide must not switch to an axis collision that drops a whole
	// component of velocity when touching a rotated wall.
	wall_angles:=[4]f32{-0.7,-0.3,0.3,0.7}
	for angle in wall_angles {
		test_map(); world_solid_boxes[0]={center={0,0,10},half={100,0.5,10},yaw=angle}
		tangent:=vec3{math.cos(angle),math.sin(angle),0}
		normal:=vec3{-tangent.y,tangent.x,0}
		c=runner(); c.pos=normal*(0.5+CHARACTER_RADIUS_M+abs(normal.x)*CHARACTER_RADIUS_M*0.7+0.005)
		c.on_ground=true; c.vel=tangent*12-normal*2
		c.slide={active=true,crouched=true,held=true,was_grounded=true,ticks=20,cooldown=52}
		i={move_fwd=1,yaw=angle}
		simulate_character_step(&c,i,SIMULATION_DT)
		expect(!c.slide.active && !simulate_character_blocked(c.pos) && dot_vec3(c.vel,tangent)>11.99,"slide release preserves tangential motion on rotated walls")
		start:=c.pos; i.yaw=angle-0.2
		for _ in 0..<90 {
			simulate_character_step(&c,i,SIMULATION_DT)
			assert(!simulate_character_blocked(c.pos),"ground sweep penetrated rotated wall")
		}
		expect(c.on_ground && !c.wallrun.active && dot_vec3(c.pos-start,tangent)>7,"ordinary walking follows rotated face after slide release")
	}
	test_map(); world_solid_boxes[0].center.y=-20
	c=runner(); c.pos={0,0,0}; c.on_ground=true; c.vel={12,0,0}; i={move_fwd=1,crouch=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	before=wallrun_speed(c.vel); i.yaw=0.7
	for _ in 0..<30 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.slide.active && c.vel.y>2 && abs(wallrun_speed(c.vel)-(before-SLIDE.drag*0.5))<0.002,"slide steering bends heading without extra speed loss")
	before=wallrun_speed(c.vel); i.yaw=-2.4
	for _ in 0..<10 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(wallrun_speed(c.vel)<before-1.9,"reverse slide input deliberately brakes momentum")
}
