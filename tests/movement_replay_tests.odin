package main

import "core:math"
import "core:fmt"

// Client_World contains large tower buffers, so keep the fixture off the stack.
movement_wire_world: Client_World

movement_test_snapshot :: proc(c: Character_State, tick: u32) -> Server_Snapshot_Packet {
	p:=Server_Snapshot_Packet{tick_id=tick,ack_input_tick=tick,entity_count=1,
		local_hop=c.hop,local_wallrun=c.wallrun,local_slide=c.slide}
	p.entities[0]={id=1,team=.Alpha,pos=c.pos,vel=c.vel,yaw=c.yaw,pitch=c.pitch,
		on_ground=c.on_ground,health=c.health,mana=c.mana,stamina=c.stamina,
		sprint_active=c.sprint_active,slow_ticks=c.slow_ticks,dead=c.dead,
		carrying_ore=c.carrying_ore,crouched=c.slide.crouched,sliding=c.slide.active}
	return p
}

test_movement_wire_replay :: proc() {
	for route in 0..<14 {
		c:=runner()
		if route==0 {
			test_map(); world_solid_boxes[1]={center={0,2,10},half={100,0.5,10}}
		} else if route==1 {
			test_map(); world_solid_boxes[0]={center={5,0,1.6},half={2,2,0.3}}
			c.pos={0,0,0}; c.on_ground=true; c.vel={12,0,0}
		} else if route==2 {
			world_map_init(); c.pos=team_spawn_position(.Alpha,0); c.vel={}; c.on_ground=true
		} else if route>=7 {
			test_map(); wallrun_course_init(); movement_ore_world={count=1}
			wallrun_ore_course_init(&movement_ore_world); g_towers=&movement_ore_world
			c.pos=WALLRUN_ORE_SPAWN; c.vel={}; c.on_ground=true
			if route==8 { c.pos={-61.066,-72.1,3.19}; c.vel={-0.2,30,0}; c.on_ground=false }
			if route==9 { c.pos={-60.926,-72,3.19}; c.vel={-19.5,30*math.sqrt(f32(1-0.65*0.65)),0}; c.on_ground=false }
			if route>=10 { wallrun_ore_seam_init() }
			if route==11 { c.pos={-61.066,-72.1,3.19}; c.vel={-0.2,30,0}; c.on_ground=false }
			if route>=12 { wallrun_ore_reverse_course_init(); c.pos=WALLRUN_ORE_REVERSE_SPAWN }
			if route==13 { c.pos={-61.066,-71.88,3.19}; c.vel={-0.2,-30,0}; c.on_ground=false }
		} else if route==3 || route>=5 {
			test_map(); wallrun_course_init(); c.pos={-41,-51.7,0}; c.vel={}; c.on_ground=true
		} else {
			test_map(); wallrun_course_init(); c.pos={-47.5,-63.7,0}; c.vel={}; c.on_ground=true
		}
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,c)
		history:[32]Character_State
		history[0]=c
		buf:[MAX_PACKET_SIZE]u8
		last_normal:=vec3{0,1,0}
		max_error:f32=0
		max_velocity_error:f32=0; timing_exact:=true
		wall_ticks,slide_ticks:int
		bend_action_tick:int; bend_action_normal:vec3; bend_action_done:bool
		delays:=[6]int{6,18,3,12,24,9}
		delivered,dropped,reordered,duplicates:int; highest_ack:int
		crossed_bend:=false
		segment_entries:=0; was_attached,second_segment_locked:bool
		ore_launched,ore_seam_crossed:bool
		ore_curve_ticks:int
		angle:f32=0; yaw:=team_spawn_yaw(.Alpha)
		for tick in 1..=600 {
			input:Input_State
			if route==0 {
				if c.wallrun.active { last_normal=c.wallrun.normal; wall_ticks+=1 }
				input={move_fwd=1,yaw=c.wallrun.active ? 0 : (last_normal.y>0 ? 0.6 : -0.6),jump=c.wallrun.active && c.wallrun.ticks>=18}
				if tick==1 { input.yaw=-0.1; input.jump=true }
			} else if route==1 {
				input={move_fwd=1,crouch=tick<30,yaw=0}
				if c.slide.active { slide_ticks+=1 }
			} else if route==2 {
				angle+=0.03; yaw=wrap_angle(yaw+0.01)
				input={move_fwd=math.cos(angle),move_str=math.sin(angle),yaw=yaw,jump=(tick-1)%120==0}
			} else if route>=7 {
				if c.wallrun.active {
					wall_ticks+=1; last_normal=c.wallrun.normal
					if !was_attached { segment_entries+=1 }
					if route>=10 {
						ore_seam_crossed=ore_seam_crossed || c.wallrun.surface==(route>=12 ? u8(NUM_SOLID_BOXES+1) : 15)
						if route>=12 && c.wallrun.surface==u8(NUM_SOLID_BOXES+1) { ore_curve_ticks+=1 }
						if c.wallrun.ticks!=u8(wall_ticks) || c.wallrun.lock_ticks!=0 { fmt.printf("[Seam replay discontinuity] route=%d tick=%d counted=%d timer=%d entries=%d pos=%v\n",route,tick,wall_ticks,c.wallrun.ticks,segment_entries,c.pos) }
						assert(c.wallrun.ticks==u8(wall_ticks) && c.wallrun.lock_ticks==0,"seam replay must retain one continuous run")
					}
				}
				if was_attached && !c.wallrun.active { ore_launched=ore_launched || (c.vel.z>0 && dot_vec3(c.vel,last_normal)>1) }
				was_attached=c.wallrun.active
				input={move_fwd=1,sprint=true,yaw=c.wallrun.active ? math.PI/2 : math.PI/2+0.1,jump=c.wallrun.active && c.wallrun.ticks>=3}
				if route>=12 { input.yaw= -math.PI/2-0.1 }
				if route>=8 {
					if c.wallrun.active || (route!=10 && route!=12) { input.yaw=math.atan2(c.vel.y,c.vel.x) }
					input.jump=c.wallrun.active && (route>=12 ? ore_curve_ticks>=3 : c.wallrun.ticks>=24)
				}
				if route>=10 && ore_launched { input.move_fwd=0; input.jump=false }
			} else if route==3 || route>=5 {
				base:f32=c.pos.x> -35 ? -0.14 : 0
				input={move_fwd=1,sprint=true,yaw=c.wallrun.active ? base : base-0.1,jump=tick==12 || (route==3 && c.wallrun.active && c.pos.x> -30)}
				if c.wallrun.active {
					wall_ticks+=1
					crossed_bend=crossed_bend || (c.pos.x> -32 && c.wallrun.normal.x>0.1)
				}
				if route>=5 {
					if bend_action_tick>0 {
						if route==5 && tick==bend_action_tick+1 {
							assert(!c.wallrun.active && c.wallrun.grace_ticks>0 && dot_vec3(c.wallrun.normal,bend_action_normal)>0.999,"wire fixture must release immediately on the new face")
							input.jump=true
						}
						if tick==bend_action_tick+(route==5 ? 2 : 1) {
							bend_action_done=!c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.z>0 && dot_vec3(c.vel,bend_action_normal)>1 && dot_vec3(c.wallrun.locked_normal,bend_action_normal)>0.999
						}
					} else if c.wallrun.active {
						n,id,found:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
						n=wallrun_face_normal(c.pos,n,wallrun_wish({move_fwd=1,yaw=base}),id)
						match:=dot_vec3(n,c.wallrun.normal)
						if found && match>=WALLRUN.normal_match && match<0.999 {
							if route==5 {
								middle:=norm_vec3(n+c.wallrun.normal)
								wish:=middle*WALLRUN.leave_input+vec3{middle.y,-middle.x,0}*math.sqrt(1-WALLRUN.leave_input*WALLRUN.leave_input)
								input.yaw=math.atan2(wish.y,wish.x)
							} else { input.jump=true }
							bend_action_tick=tick; bend_action_normal=n
						}
					}
				}
			} else {
				if c.wallrun.active {
					wall_ticks+=1
					if !was_attached {
						segment_entries+=1
						if segment_entries==2 { second_segment_locked=c.wallrun.lock_ticks>0 && c.wallrun.surface==13 }
					}
				}
				was_attached=c.wallrun.active
				input={move_fwd=1,sprint=true,yaw=c.wallrun.active ? 0 : -0.1,jump=tick==12 || (c.wallrun.active && segment_entries==2 && c.wallrun.ticks>=18)}
			}
			q:=input_quantize(input)
			ip:=Client_Input_Packet{count=1,newest_tick=u32(tick)}; ip.inputs[0]=q
			n:=serialize_client_input(&ip,buf[:]); decoded_input,input_ok:=deserialize_client_input(buf[:n])
			assert(input_ok && decoded_input.inputs[0]==q,"predicted input must equal actual wire input")
			simulate_character_step(&c,decoded_input.inputs[0],SIMULATION_DT)
			history[tick%32]=c
			client_prediction_step(&world.prediction,u32(tick),q)
			if tick>(route>=5 ? 24 : 6) && tick%3==0 {
				lost:=route>=5 && tick%45>=18 && tick%45<27
				if lost { dropped+=1 } else {
					ack:=tick-(route>=5 ? delays[(tick/3)%len(delays)] : 6)
					if ack<highest_ack { reordered+=1 }
					highest_ack=max(highest_ack,ack); delivered+=1
					p:=movement_test_snapshot(history[ack%32],u32(ack))
					n=serialize_server_snapshot(&p,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:n])
					assert(ok,"full movement snapshot must decode")
					world.local_time=f64(tick)/60
					client_world_apply_snapshot(world,&decoded)
					if route>=5 && delivered%5==0 { client_world_apply_snapshot(world,&decoded); duplicates+=1 }
				}
			}
			max_error=max(max_error,len_vec3(world.prediction.predicted_char.pos-c.pos))
			max_velocity_error=max(max_velocity_error,len_vec3(world.prediction.predicted_char.vel-c.vel))
			timing_exact=timing_exact && world.prediction.predicted_char.wallrun==c.wallrun && world.prediction.predicted_char.slide==c.slide && world.prediction.predicted_char.hop==c.hop
		}
		fmt.printf("[Replay] route=%d max_error=%.8f corrections=%d walls=%d slides=%d\n",route,max_error,world.prediction.mispredict_count,wall_ticks,slide_ticks)
		expect(max_error<0.00001 && world.prediction.mispredict_count==0,"full serialized movement snapshot replays without positional drift")
		expect(world.prediction.predicted_char.wallrun==c.wallrun && world.prediction.predicted_char.slide==c.slide && world.prediction.predicted_char.hop==c.hop,"full snapshot retains all movement timing state")
		expect(timing_exact && max_velocity_error<0.00001,"serialized replay retains velocity and movement state on every tick")
		if route==0 { expect(wall_ticks>10,"wire replay exercises wall runs and jumps") }
		if route==1 { expect(slide_ticks>10 && c.pos.x>8 && !c.slide.crouched,"wire replay exercises slide and blocked stand-up") }
		if route==3 { expect(wall_ticks>30 && crossed_bend,"wire replay crosses the shallow joined wall with delayed snapshots") }
		if route==4 { expect(segment_entries==2 && second_segment_locked && wall_ticks>30,"wire replay chains disconnected coplanar segments while the old lock remains active") }
		if route>=7 {
			expect(segment_entries==1 && wall_ticks>=((route>=8 && route<12) ? 24 : 3) && ore_launched,"wire replay reaches the exposed ore core and jumps outward")
			expect(delivered>0 && reordered>0 && dropped>0 && duplicates>0,"ore replay exercises delayed reordered missing and duplicate snapshots")
		}
		if route>=10 { expect(ore_seam_crossed && (route<12 || ore_curve_ticks>=3),"serialized replay crosses the ore and flat seam in either direction") }
		if route==5 || route==6 {
			fmt.printf("[Bend transport] route=%d action_tick=%d delivered=%d reordered=%d dropped=%d duplicates=%d\n",route,bend_action_tick,delivered,reordered,dropped,duplicates)
			expect(bend_action_tick>0 && bend_action_done && wall_ticks>10,"wire replay performs the current-face release or jump at the seam")
			expect(delivered>0 && reordered>0 && dropped>0 && duplicates>0,"seam replay actually exercises delayed reordered missing and duplicate snapshots")
		}
	}
	test_stale_movement_snapshot()
}

test_stale_movement_snapshot :: proc() {
	test_map()
	c:=runner()
	input:=input_quantize(Input_State{move_fwd=1,yaw=0})
	simulate_character_step(&c,input,SIMULATION_DT)
	assert(c.wallrun.active,"stale fixture must capture an attached owner")
	world:=&movement_wire_world; world^={}; world.local_entity_id=1
	old:=movement_test_snapshot(c,1)
	old.pad_count=1; old.pads[0]={id=1,team=.Alpha,pos={50,50,1},life=5}
	old_bytes:[MAX_PACKET_SIZE]u8
	old_size:=serialize_server_snapshot(&old,old_bytes[:])
	initial,ok:=deserialize_server_snapshot(old_bytes[:old_size]); assert(ok)
	world.local_time=1.0/60
	client_world_apply_snapshot(world,&initial)
	latest:Server_Snapshot_Packet
	buf:[MAX_PACKET_SIZE]u8
	for tick in 2..=220 {
		simulate_character_step(&c,input,SIMULATION_DT)
		client_prediction_step(&world.prediction,u32(tick),input)
		world.local_time=f64(tick)/60
		if tick%6==0 {
			p:=movement_test_snapshot(c,u32(tick))
			p.pad_count=1; p.pads[0]={id=2,team=.Alpha,pos={70,70,1},life=4}
			size:=serialize_server_snapshot(&p,buf[:])
			latest,ok=deserialize_server_snapshot(buf[:size]); assert(ok)
			client_world_apply_snapshot(world,&latest)
		}
	}
	assert(len_vec3(world.prediction.predicted_char.pos-c.pos)<0.00001,"stale fixture must be synchronized before the delayed packet")
	before:=world.prediction.predicted_char
	before_clock:=client_world_render_tick(world)
	before_ack:=world.prediction.last_ack_tick
	stale,decoded:=deserialize_server_snapshot(old_bytes[:old_size]); assert(decoded)
	client_world_apply_snapshot(world,&stale)
	fmt.printf("[Stale snapshot] age=219 retained_inputs=%d displacement=%.4f clock_change=%.1f\n",PREDICTION_BUFFER_SIZE,len_vec3(world.prediction.predicted_char.pos-before.pos),client_world_render_tick(world)-before_clock)
	expect(world.prediction.predicted_char==before && world.prediction.last_ack_tick==before_ack,"snapshot older than retained input history cannot rewind current movement")
	expect(client_world_render_tick(world)==before_clock,"stale snapshot cannot move the remote interpolation clock backward")
	expect(world.prediction.pad_count==1 && world.prediction.pads[0].id==2,"stale snapshot cannot restore departed movement pads")
	world.prediction.pads[0].ridden=true
	client_world_apply_snapshot(world,&latest)
	expect(world.prediction.predicted_char==before && world.prediction.pads[0].ridden,"duplicate snapshot cannot clear a predicted pad use or replay movement twice")
	client_world_reset_session(world); world.local_entity_id=1
	client_world_apply_snapshot(world,&initial)
	expect(world.prediction.initialized && world.prediction.last_ack_tick==1 && world.latest_server_tick==1,"new session accepts a lower server tick after clearing snapshot ordering")
	initial.tick_id=2; initial.ack_input_tick=2; initial.local_wallrun.ticks+=1
	client_world_apply_snapshot(world,&initial)
	expect(world.prediction.last_ack_tick==2 && world.prediction.predicted_char.wallrun.ticks==initial.local_wallrun.ticks,"new session continues accepting fresh snapshots after its first packet")
	initial.tick_id=3; initial.local_wallrun={}; initial.entities[0].vel={3,4,5}
	client_world_apply_snapshot(world,&initial)
	expect(world.prediction.last_ack_tick==2 && world.prediction.predicted_char.vel==vec3{3,4,5} && !world.prediction.predicted_char.wallrun.active,"fresh server state is accepted even when no newer input has been acknowledged")
	client_world_reset_session(world); world.local_entity_id=1
	initial.tick_id=0; initial.ack_input_tick=0
	client_world_apply_snapshot(world,&initial)
	expect(world.prediction.initialized && world.have_server_tick && world.latest_server_tick==0,"the first snapshot at server tick zero is accepted")
	before=world.prediction.predicted_char
	initial.entities[0].vel={9,9,9}
	client_world_apply_snapshot(world,&initial)
	expect(world.prediction.predicted_char==before,"a duplicate of server tick zero is still ignored")
}
