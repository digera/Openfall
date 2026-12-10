package main

import "core:math"
import "core:fmt"

test_ore_substep_input :: proc(reverse: bool = false) {
	test_map(); world_solid_boxes[0]={center={190,190,5},half={1,1,5}}
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	movement_ore_world.towers[0].base={}; g_towers=&movement_ore_world
	speeds:=[3]f32{8,18,30}; directions:=[2]f32{1,-1}
	cases,release_failures,jump_failures,replay_failures:int
	for speed in speeds { for direction in directions { for angle_index in 0..<16 {
		angle:=f32(angle_index)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}; tangent:=vec3{-n.y,n.x,0}*direction
		x_offset:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		c:=runner(); c.pos=n*(CORE_RADIUS+CHARACTER_RADIUS_M+0.01)+vec3{x_offset,0,3.19}; c.vel=tangent*speed
		actual,surface,found:=wallrun_probe(c.pos,-n,WALLRUN.probe)
		assert(found && surface==u8(NUM_SOLID_BOXES+1))
		entry_input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(tangent.y,tangent.x)})
		assert(wallrun_enter(&c,entry_input,actual,surface))
		pace:=wallrun_speed(c.vel)
		// Resolve the opening tick and cap before locating the first short
		// step. At exactly 30 m/s, float rounding can select five or six steps.
		prepared:=c; wallrun_tick(&prepared,entry_input,false,SIMULATION_DT)
		flight_velocity:=clamp_horizontal(prepared.vel,CHARACTER_MAX_SPEED)
		sweeps:=max(int(math.ceil(wallrun_speed(flight_velocity)*SIMULATION_DT/WALLRUN.curve_step)),1)
		next_n,next_surface,next_found:=wallrun_probe(c.pos+flight_velocity*(SIMULATION_DT/f32(sweeps)),-prepared.wallrun.normal,WALLRUN.probe)
		assert(next_found && next_surface==surface && dot_vec3(actual,next_n)>=WALLRUN.normal_match)
		middle:=norm_vec3(actual+next_n); turn:=norm_vec3(next_n-actual)
		wish:=middle*WALLRUN.leave_input+turn*math.sqrt(1-WALLRUN.leave_input*WALLRUN.leave_input)
		old_heading:=norm_vec3(flight_velocity-actual*dot_vec3(flight_velocity,actual))
		new_heading:=norm_vec3(flight_velocity-next_n*dot_vec3(flight_velocity,next_n))
		if reverse {
			middle=norm_vec3(old_heading+new_heading); turn=norm_vec3(new_heading-old_heading)
			wish=middle*WALLRUN.reverse_dot-turn*math.sqrt(1-WALLRUN.reverse_dot*WALLRUN.reverse_dot)
		}
		input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(wish.y,wish.x)})
		wish=wallrun_wish(input)
		// Keep only wishes accepted on the old face and rejected on the next.
		// Nearest body samples can turn oppositely, covering reverse rejection.
		if dot_vec3(wish,actual)>=WALLRUN.leave_input || dot_vec3(wish,old_heading)<WALLRUN.reverse_dot { continue }
		if reverse {
			if dot_vec3(wish,next_n)>WALLRUN.leave_input || dot_vec3(wish,new_heading)>=WALLRUN.reverse_dot { continue }
		} else if dot_vec3(wish,next_n)<=WALLRUN.leave_input { continue }
		control:=c
		simulate_character_step(&control,entry_input,SIMULATION_DT)
		assert(control.wallrun.active,"forward control must retain curved contact")
		before:=c
		simulate_character_step(&c,input,SIMULATION_DT)
		if c.wallrun.active || c.wallrun.grace_ticks!=WALLRUN.grace_ticks || c.wallrun.lock_ticks!=WALLRUN.lock_ticks || c.wallrun.ticks!=before.wallrun.ticks+1 || dot_vec3(c.wallrun.normal,next_n)<0.9999 || wallrun_speed(c.vel-before.vel)>0.002 || wallrun_speed(c.pos-(before.pos+before.vel*SIMULATION_DT))>0.002 || simulate_character_blocked(c.pos) { release_failures+=1 }
		released:=c; release_input:=input
		input.jump=true
		if reverse { input.yaw=entry_input.yaw }
		simulate_character_step(&c,input,SIMULATION_DT)
		if c.wallrun.active || c.wallrun.grace_ticks!=0 || c.hop.buffer_ticks!=0 || c.vel.z<=0 || dot_vec3(c.wallrun.locked_normal,next_n)<0.9999 || dot_vec3(c.vel,next_n)<wallrun_speed(c.vel)*0.5 || wallrun_speed(c.vel)<min(pace+WALLRUN.jump_boost,CHARACTER_MAX_SPEED)-0.01 || simulate_character_blocked(c.pos) { jump_failures+=1 }
		if !ore_input_replay(before,released,c,release_input,input) { replay_failures+=1 }
		cases+=1
	} } }
	fmt.printf("[Ore substep input] reverse=%v cases=%d release_failures=%d jump_failures=%d replay_failures=%d\n",reverse,cases,release_failures,jump_failures,replay_failures)
	expect(cases==(reverse ? 8 : 88) && release_failures==0,"new outward or reverse input during a curved sweep releases before steering and preserves free travel")
	expect(jump_failures==0,"substep input release supplies the actual departure normal to the following grace jump")
	expect(replay_failures==0,"delayed serialized release and grace-jump snapshots replay exact movement, including duplicate and reordered delivery")
}

ore_input_replay :: proc(before,released,jumped: Character_State, release_input,jump_input: Input_State) -> bool {
	world:=&movement_wire_world; world^={}; world.local_entity_id=1
	client_prediction_reconcile(&world.prediction,0,before)
	client_prediction_step(&world.prediction,1,release_input)
	client_prediction_step(&world.prediction,2,jump_input)
	c:=jumped
	for tick in 3..=12 {
		simulate_character_step(&c,{},SIMULATION_DT)
		client_prediction_step(&world.prediction,u32(tick),{})
	}
	world.local_time=12*f64(SIMULATION_DT)
	buffer:[MAX_PACKET_SIZE]u8
	// Release arrives ten ticks late, then the jump, a duplicate and the
	// older release. Both acknowledged states must replay the same outcome.
	acks:=[4]u32{1,2,2,1}
	for ack in acks {
		snapshot:=movement_test_snapshot(ack==1 ? released : jumped,ack)
		n:=serialize_server_snapshot(&snapshot,buffer[:]); decoded,ok:=deserialize_server_snapshot(buffer[:n])
		assert(ok)
		client_world_apply_snapshot(world,&decoded)
		p:=world.prediction.predicted_char
		if len_vec3(p.pos-c.pos)>0.00001 || len_vec3(p.vel-c.vel)>0.00001 || p.wallrun!=c.wallrun || p.hop!=c.hop || p.slide!=c.slide || world.prediction.mispredict_count!=0 { return false }
	}
	return true
}
