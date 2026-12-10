package main

import "core:math"
import "core:fmt"

test_ore_physical_chains :: proc() {
	test_map(); world_solid_boxes[0]={center={190,190,5},half={1,1,5}}
	g_towers=&movement_ore_world
	speeds:=[3]f32{8,18,30}; directions:=[2]f32{1,-1}; flights:=[3]int{6,10,14}
	cases,failures,replay_failures:int
	buffer_cases,buffer_failures,buffer_replay_failures:int
	for speed in speeds { for direction in directions { for flight in flights { for angle_index in 0..<16 {
		movement_ore_world={count=1}
		t:=&movement_ore_world.towers[0]
		t^={pylon_id=0,max_count=8,node_radius=0.5,stack_step=2,design_height=15,design_radius=0.8}
		tower_build_full(t)
		for index in 0..<7 { t.nodes[index].alive=false; t.nodes[index].hp=0 }
		tower_resort_nodes(t); tower_recompute(t)
		angle:=f32(angle_index)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}; tangent:=vec3{-n.y,n.x,0}*direction
		x_offset:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		initial:=runner(); initial.pos=n*(CORE_RADIUS+CHARACTER_RADIUS_M+0.01)+vec3{x_offset,0,3.19}; initial.vel=tangent*speed-n*0.2
		entry_input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(tangent.y,tangent.x)})
		planned:=initial; simulate_character_step(&planned,entry_input,SIMULATION_DT)
		assert(planned.wallrun.active && planned.wallrun.surface==u8(NUM_SOLID_BOXES+1))
		jump_input:=input_quantize(Input_State{move_fwd=1,jump=true,yaw=math.atan2(planned.vel.y,planned.vel.x)})
		simulate_character_step(&planned,jump_input,SIMULATION_DT)
		assert(!planned.wallrun.active && planned.vel.z>0)
		// Place the second core before the measured run, across a real air
		// gap on the outgoing jump path. No body pose is edited during play.
		launch_n:=planned.wallrun.locked_normal
		x_offset=abs(launch_n.x)>0.001 ? (launch_n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		other:=&movement_ore_world.towers[1]; other^=t^; other.pylon_id=1
		other.base=planned.pos+vec3{planned.vel.x,planned.vel.y,0}*(f32(flight)*SIMULATION_DT)+launch_n*(CORE_RADIUS+CHARACTER_RADIUS_M+0.01)+vec3{x_offset,0,0}
		other.base.z=0; movement_ore_world.count=2
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,initial)
		history:[64]Character_State; history[0]=initial
		packet_buffer:[MAX_PACKET_SIZE]u8
		delays:=[3]int{3,9,6}; replay_exact:=true; delivered,skipped:int
		c:=initial; simulate_character_step(&c,entry_input,SIMULATION_DT)
		history[1]=c; client_prediction_step(&world.prediction,1,entry_input)
		assert(c.wallrun.active && c.wallrun.surface==u8(NUM_SOLID_BOXES+1))
		simulate_character_step(&c,jump_input,SIMULATION_DT)
		history[2]=c; client_prediction_step(&world.prediction,2,jump_input)
		assert(len_vec3(c.pos-planned.pos)<0.00001 && len_vec3(c.vel-planned.vel)<0.00001,"target core must not alter the launch")
		pace:=wallrun_speed(c.vel); launch_yaw:=math.atan2(c.vel.y,c.vel.x)
		attached_ticks,air_ticks,arrival_tick:int; chained,jumped_again,clear,locked,kept_speed:=false,false,true,false,true
		for tick in 1..=32 {
			was_attached:=c.wallrun.active
			depart_normal:=c.wallrun.normal
			input:=input_quantize(Input_State{move_fwd=1,yaw=was_attached ? math.atan2(c.vel.y,c.vel.x) : launch_yaw,jump=attached_ticks>=3})
			if was_attached && input.jump {
				current,surface,found:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
				assert(found && surface==u8(NUM_SOLID_BOXES+2) && dot_vec3(current,c.wallrun.normal)>=WALLRUN.normal_match,"second jump must have a real compatible current face")
				depart_normal=current
			}
			simulate_character_step(&c,input,SIMULATION_DT)
			wire_tick:=tick+2; history[wire_tick]=c
			client_prediction_step(&world.prediction,u32(wire_tick),input)
			if wire_tick>=10 && wire_tick%2==0 {
				ack:=wire_tick-delays[(wire_tick/2)%len(delays)]
				snapshot:=movement_test_snapshot(history[ack],u32(ack))
				nbytes:=serialize_server_snapshot(&snapshot,packet_buffer[:]); decoded,ok:=deserialize_server_snapshot(packet_buffer[:nbytes]); assert(ok)
				world.local_time=f64(wire_tick)*f64(SIMULATION_DT)
				client_world_apply_snapshot(world,&decoded); delivered+=1
				client_world_apply_snapshot(world,&decoded) // duplicate delivery
				snapshot=movement_test_snapshot(history[ack-1],u32(ack-1))
				nbytes=serialize_server_snapshot(&snapshot,packet_buffer[:]); decoded,ok=deserialize_server_snapshot(packet_buffer[:nbytes]); assert(ok)
				client_world_apply_snapshot(world,&decoded) // older real state after the newer acknowledgement
			} else if wire_tick>=10 { skipped+=1 }
			predicted:=world.prediction.predicted_char
			replay_exact=replay_exact && len_vec3(predicted.pos-c.pos)<0.00001 && len_vec3(predicted.vel-c.vel)<0.00001 && predicted.wallrun==c.wallrun && predicted.hop==c.hop && predicted.slide==c.slide && world.prediction.mispredict_count==0
			clear=clear && !simulate_character_blocked(c.pos) && !c.on_ground
			if c.wallrun.active {
				if !chained {
					arrival_tick=tick
					chained=c.wallrun.surface==u8(NUM_SOLID_BOXES+2)
					locked=c.wallrun.lock_ticks>0 && c.wallrun.locked_surfaces==(u32(1)<<NUM_SOLID_BOXES)
					kept_speed=wallrun_speed(c.vel)>=min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED)-0.01
				}
				attached_ticks+=1
			} else if !chained { air_ticks+=1 }
			if was_attached && input.jump {
				jumped_again= !c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.z>0 && dot_vec3(c.vel,depart_normal)>wallrun_speed(c.vel)*0.5 && dot_vec3(c.wallrun.locked_normal,depart_normal)>0.9999 && c.wallrun.locked_surfaces==(u32(1)<<uint(NUM_SOLID_BOXES+1))
				break
			}
		}
		ok:=chained && attached_ticks>=3 && air_ticks>0 && locked && kept_speed && clear && jumped_again
		if !ok {
			if failures<12 { fmt.printf("[Ore chain failure] speed=%.1f direction=%.0f flight=%d angle=%d chained=%v attached=%d air=%d locked=%v speed=%v clear=%v jumped=%v\n",speed,direction,flight,angle_index,chained,attached_ticks,air_ticks,locked,kept_speed,clear,jumped_again) }
			failures+=1
		}
		if !replay_exact || delivered==0 || skipped==0 { replay_failures+=1 }
		if flight>=10 {
			n,bad,replay_bad:=test_ore_buffered_transfer(planned,arrival_tick)
			buffer_cases+=n; buffer_failures+=bad; buffer_replay_failures+=replay_bad
		}
		cases+=1
	} } } }
	fmt.printf("[Ore physical chains] cases=%d failures=%d replay_failures=%d\n",cases,failures,replay_failures)
	expect(cases==288 && failures==0,"airborne travel chains onto a separate curved core during lockout, preserves momentum and jumps again")
	expect(replay_failures==0,"physical curved chains replay exact movement through delayed duplicated and reordered snapshots")
	fmt.printf("[Ore buffered transfers] cases=%d failures=%d replay_failures=%d\n",buffer_cases,buffer_failures,buffer_replay_failures)
	expect(buffer_cases==960 && buffer_failures==0,"fresh early presses jump once on chained curved contact; expired held presses remain attached without another jump")
	expect(buffer_replay_failures==0,"buffered curved transfers replay exact buffered input and replacement locks after delayed reordered snapshots")
	test_ore_chain_course()
}

test_ore_buffered_transfer :: proc(launch: Character_State, arrival: int) -> (cases,failures,replay_failures: int) {
	assert(arrival>int(HOP_GRACE_TICKS)+2,"buffer fixture must release the first jump before pressing again")
	for early in 0..=int(HOP_GRACE_TICKS)+1 {
		press:=arrival-early
		c:=launch; launch_yaw:=math.atan2(c.vel.y,c.vel.x); pace:=wallrun_speed(c.vel)
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,c)
		history:[64]Character_State; history[0]=c
		valid:=early<=int(HOP_GRACE_TICKS); correct:=true
		for tick in 1..=arrival+3 {
			input:=input_quantize(Input_State{move_fwd=1,yaw=(c.wallrun.active || tick>arrival) ? math.atan2(c.vel.y,c.vel.x) : launch_yaw,jump=tick>=press})
			simulate_character_step(&c,input,SIMULATION_DT)
			client_prediction_step(&world.prediction,u32(tick),input); history[tick]=c
			correct=correct && !simulate_character_blocked(c.pos) && !c.on_ground
			if tick<arrival {
				correct=correct && !c.wallrun.active && c.wallrun.locked_surfaces==(u32(1)<<NUM_SOLID_BOXES)
			}
			if tick==press { correct=correct && c.hop.jump_held && (tick==arrival || c.hop.buffer_ticks==HOP_GRACE_TICKS+1) }
			if tick==arrival {
				correct=correct && c.wallrun.surface==u8(NUM_SOLID_BOXES+2) && c.wallrun.ticks==1 && c.hop.buffer_ticks==0
				if valid {
					correct=correct && !c.wallrun.active && c.wallrun.grace_ticks==0 && c.wallrun.lock_ticks==WALLRUN.lock_ticks && c.vel.z>0 && c.wallrun.locked_surfaces==(u32(1)<<uint(NUM_SOLID_BOXES+1)) && dot_vec3(c.vel,c.wallrun.locked_normal)>wallrun_speed(c.vel)*0.5 && abs(wallrun_speed(c.vel)-min(pace+WALLRUN.entry_boost+WALLRUN.jump_boost,CHARACTER_MAX_SPEED))<0.01
				} else { correct=correct && c.wallrun.active && c.wallrun.lock_ticks>0 && c.wallrun.locked_surfaces==(u32(1)<<NUM_SOLID_BOXES) && abs(wallrun_speed(c.vel)-min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED))<0.01 }
			}
			if tick>arrival {
				correct=correct && c.hop.jump_held && c.hop.buffer_ticks==0 && c.wallrun.active== !valid
				if valid { correct=correct && c.wallrun.ticks==1 && c.wallrun.lock_ticks==WALLRUN.lock_ticks-u8(tick-arrival) }
			}
		}
		if !correct {
			if failures==0 { fmt.printf("[Ore buffered failure] pace=%.2f early=%d arrival=%d active=%v ticks=%d lock=%d speed=%.3f\n",pace,early,arrival,c.wallrun.active,c.wallrun.ticks,c.wallrun.lock_ticks,wallrun_speed(c.vel)) }
			failures+=1
		}
		world.local_time=f64(arrival+3)*f64(SIMULATION_DT)
		buf:[MAX_PACKET_SIZE]u8; acks:=[4]int{press,arrival,press,arrival}
		for ack in acks {
			snapshot:=movement_test_snapshot(history[ack],u32(ack))
			n:=serialize_server_snapshot(&snapshot,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:n]); assert(ok)
			client_world_apply_snapshot(world,&decoded)
			p:=world.prediction.predicted_char
			if len_vec3(p.pos-c.pos)>0.00001 || len_vec3(p.vel-c.vel)>0.00001 || p.wallrun!=c.wallrun || p.hop!=c.hop || world.prediction.mispredict_count!=0 { replay_failures+=1; break }
		}
		cases+=1
	}
	return
}

test_ore_chain_course :: proc() {
	test_map(); wallrun_course_init(); movement_ore_world={}; wallrun_ore_chain_init(&movement_ore_world); g_towers=&movement_ore_world
	c:=runner(); c.pos=WALLRUN_ORE_SPAWN; c.vel={}; c.on_ground=true
	entries,jumps,air_ticks,locked_entries:int; previous:bool
	world:=&movement_wire_world; world^={}; world.local_entity_id=1
	client_prediction_reconcile(&world.prediction,0,c)
	history:[181]Character_State; history[0]=c
	packet_buffer:[MAX_PACKET_SIZE]u8; delays:=[3]int{6,12,3}
	replay_exact:=true; delivered,dropped,last_tick:int
	for tick in 1..=180 {
		input:=input_quantize(Input_State{move_fwd=1,sprint=true,yaw=(c.wallrun.active || jumps>0) ? math.atan2(c.vel.y,c.vel.x) : math.PI/2+0.1,jump=c.wallrun.active && c.wallrun.ticks>=3})
		before:=c; normal:=c.wallrun.normal
		if input.jump { normal,_,_=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe) }
		simulate_character_step(&c,input,SIMULATION_DT)
		history[tick]=c; last_tick=tick
		client_prediction_step(&world.prediction,u32(tick),input)
		world.local_time=f64(tick)*f64(SIMULATION_DT)
		if tick>12 && tick%3==0 {
			if tick%12==0 { dropped+=1 } else {
				ack:=tick-delays[(tick/3)%len(delays)]
				snapshot:=movement_test_snapshot(history[ack],u32(ack))
				nbytes:=serialize_server_snapshot(&snapshot,packet_buffer[:]); decoded,ok:=deserialize_server_snapshot(packet_buffer[:nbytes]); assert(ok)
				client_world_apply_snapshot(world,&decoded); delivered+=1
				client_world_apply_snapshot(world,&decoded)
			}
		}
		predicted:=world.prediction.predicted_char
		replay_exact=replay_exact && len_vec3(predicted.pos-c.pos)<0.00001 && len_vec3(predicted.vel-c.vel)<0.00001 && predicted.wallrun==c.wallrun && predicted.hop==c.hop && predicted.slide==c.slide && world.prediction.mispredict_count==0
		assert(!simulate_character_blocked(c.pos) && (entries==0 || !c.on_ground),"playable chain must stay clear and airborne after entry")
		if c.wallrun.active && !previous {
			entries+=1
			assert(c.wallrun.surface==u8(NUM_SOLID_BOXES+entries),"playable chain must visit each core in order")
			assert(wallrun_speed(c.vel)>=min(wallrun_speed(before.vel)+WALLRUN.entry_boost,CHARACTER_MAX_SPEED)-0.01,"each chained entry must retain and boost speed")
			if entries>1 {
				assert(c.wallrun.lock_ticks>0 && c.wallrun.locked_surfaces==(u32(1)<<uint(NUM_SOLID_BOXES+entries-2)),"each transfer must retain the immediately preceding core's lock")
				locked_entries+=1
			}
		}
		if jumps>0 && jumps<len(WALLRUN_ORE_CHAIN_BASES) && !c.wallrun.active { air_ticks+=1 }
		if input.jump {
			assert(!c.wallrun.active && c.vel.z>0 && dot_vec3(c.vel,normal)>wallrun_speed(c.vel)*0.5 && dot_vec3(c.wallrun.locked_normal,normal)>0.9999,"playable chain jump must launch from the present face")
			jumps+=1
			if jumps==len(WALLRUN_ORE_CHAIN_BASES) { break }
		}
		previous=c.wallrun.active
	}
	fmt.printf("[Ore chain course] entries=%d jumps=%d air_ticks=%d locked_transfers=%d speed=%.3f height=%.3f\n",entries,jumps,air_ticks,locked_entries,wallrun_speed(c.vel),c.pos.z)
	expect(entries==len(WALLRUN_ORE_CHAIN_BASES) && jumps==entries && air_ticks>0 && locked_entries==entries-1,"playable course sustains airborne curved chains with a fresh departure lock at every transfer")
	// Deliver an actual attached state from the final core after its jump,
	// forcing the third departure and replacement lock through replay too.
	ack:=last_tick-1; assert(history[ack].wallrun.active)
	snapshot:=movement_test_snapshot(history[ack],u32(ack))
	nbytes:=serialize_server_snapshot(&snapshot,packet_buffer[:]); decoded,ok:=deserialize_server_snapshot(packet_buffer[:nbytes]); assert(ok)
	client_world_apply_snapshot(world,&decoded)
	predicted:=world.prediction.predicted_char
	replay_exact=replay_exact && len_vec3(predicted.pos-c.pos)<0.00001 && len_vec3(predicted.vel-c.vel)<0.00001 && predicted.wallrun==c.wallrun && predicted.hop==c.hop && world.prediction.mispredict_count==0
	expect(replay_exact && delivered>0 && dropped>0,"the sustained playable chain replays every transfer and final jump exactly after delayed missing duplicated and reordered snapshots")
}
