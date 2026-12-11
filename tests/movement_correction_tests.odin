package main

import "core:math"
import "core:fmt"

test_wall_contact_corrections :: proc() {
	speeds:=[3]f32{8,18,30}; directions:=[2]f32{1,-1}
	cases,replay_failures,continuity_failures,camera_failures,eye_shifts,small,limited:int
	max_eye_shift:f32
	max_correction:f32
	for geometry in 0..<2 { for kind in 0..<2 { for jump in 0..<2 { for speed in speeds { for direction in directions { for orientation in 0..<16 {
		test_map(); world_solid_boxes[0]={center={190,190,5},half={1,1,5}}
		angle:=f32(orientation)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}; tangent:=vec3{-n.y,n.x,0}*direction
		radius:f32=CHARACTER_RADIUS_M
		if geometry==0 {
			world_solid_boxes[0]={center= -n+vec3{0,0,10},half={1,50,10},yaw=angle}
		} else {
			movement_ore_world={}; wallrun_ore_chain_init(&movement_ore_world)
			movement_ore_world.count=1; movement_ore_world.towers[0].base={}; g_towers=&movement_ore_world
			radius+=CORE_RADIUS
		}
		x_offset:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		near:=n*(radius+0.01)+vec3{x_offset,0,3.19}
		authority:=runner(); authority.pos=near+n*(kind==0 ? 0 : 0.2); authority.vel=tangent*speed-n*0.2
		local:=authority; local.pos=near+n*(kind==0 ? 0.2 : 0)
		assert(!simulate_character_blocked(authority.pos) && !simulate_character_blocked(local.pos))
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,local)
		history:[7]Character_State
		for tick in 1..=6 {
			input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(tangent.y,tangent.x),jump=jump==1 && tick==3})
			simulate_character_step(&authority,input,SIMULATION_DT)
			client_prediction_step(&world.prediction,u32(tick),input); history[tick]=authority
			if tick==1 { assert(authority.wallrun.active!=world.prediction.predicted_char.wallrun.active,"correction fixture must actually disagree about contact") }
		}
		before:=world.prediction.predicted_char
		alphas:=[3]f32{0,0.5,1}; old_render,old_eyes:[3]vec3
		for alpha,index in alphas {
			old_render[index]=client_prediction_render_pos(&world.prediction,alpha)
			old_eyes[index]=camera_safe_eye(before,old_render[index]+vec3{0,0,character_eye_height(before)})
		}
		distance:=len_vec3(before.pos-authority.pos); max_correction=max(max_correction,distance)
		packet:=movement_test_snapshot(history[2],2); buffer:[MAX_PACKET_SIZE]u8
		nbytes:=serialize_server_snapshot(&packet,buffer[:]); decoded,ok:=deserialize_server_snapshot(buffer[:nbytes]); assert(ok)
		world.local_time=6*f64(SIMULATION_DT); client_world_apply_snapshot(world,&decoded)
		p:=world.prediction.predicted_char
		if len_vec3(p.pos-authority.pos)>0.00001 || len_vec3(p.vel-authority.vel)>0.00001 || p.wallrun!=authority.wallrun || p.hop!=authority.hop || p.slide!=authority.slide || world.prediction.mispredict_count!=1 { replay_failures+=1 }
		if distance<MOVEMENT_CAMERA.correction_limit-0.001 {
			small+=1
			for alpha,index in alphas { if len_vec3(client_prediction_render_pos(&world.prediction,alpha)-old_render[index])>0.00001 { continuity_failures+=1; break } }
		} else { limited+=1 }
		eye_shift:f32
		for alpha,index in alphas {
			eye:=camera_safe_eye(p,client_prediction_render_pos(&world.prediction,alpha)+vec3{0,0,character_eye_height(p)})
			eye_shift=max(eye_shift,len_vec3(eye-old_eyes[index]))
		}
		max_eye_shift=max(max_eye_shift,eye_shift)
		if eye_shift>0.00001 { eye_shifts+=1 }
		camera_clear:=true
		for _ in 0..<120 {
			desired:=client_prediction_render_pos(&world.prediction,1)+vec3{0,0,character_eye_height(p)}
			eye:=camera_safe_eye(p,desired)
			camera_clear=camera_clear && world_point_free(eye,MOVEMENT_CAMERA.clearance)
			old_length:=len_vec3(world.prediction.smooth_offset)
			client_prediction_decay_offset(&world.prediction,1.0/120)
			camera_clear=camera_clear && len_vec3(world.prediction.smooth_offset)<=old_length+0.000001
		}
		if !camera_clear || len_vec3(world.prediction.smooth_offset)>0.0001 || world.prediction.predicted_char!=p { camera_failures+=1 }
		cases+=1
	} } } } } }
	fmt.printf("[Wall corrections] cases=%d max_distance=%.3f small=%d limited=%d replay_failures=%d continuity_failures=%d camera_failures=%d\n",cases,max_correction,small,limited,replay_failures,continuity_failures,camera_failures)
	fmt.printf("[Corrected eye] shifted_cases=%d max_shift=%.6f m\n",eye_shifts,max_eye_shift)
	expect(cases==768 && replay_failures==0,"authoritative missed and false wall contacts replay exact momentum jumps and lock state after real prediction errors")
	expect(small==cases && limited==0 && continuity_failures==0,"all wall corrections below the hard-snap threshold preserve the interpolated render position at every tested alpha")
	expect(eye_shifts==0,"camera clearance also preserves the final eye position across the tested wall-contact corrections")
	expect(camera_failures==0,"corrected wall cameras stay clear while the offset decays without changing physical momentum")
	test_correction_budget()
	test_occluded_wall_corrections()
}

test_occluded_wall_corrections :: proc() {
	speeds:=[3]f32{8,18,30}; directions:=[2]f32{-1,1}; delays:=[3]int{1,3,6}
	cases,failures,clipped,released:int
	max_distance,max_eye_jump:f32
	for orientation in 0..<16 { for speed in speeds { for direction in directions { for delay in delays {
		test_map()
		a:=f32(orientation)*math.PI/8; n:=vec3{math.cos(a),math.sin(a),0}; tangent:=vec3{-n.y,n.x,0}*direction
		b:=&world_solid_boxes[0]; b^={center={0,0,10},half={0.5,50,10},yaw=a}
		x_offset:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		authority:=runner(); authority.pos=n*(0.5+CHARACTER_RADIUS_M+0.01)+vec3{x_offset,0,3.19}; authority.vel=tangent*speed-n*0.2
		input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(tangent.y,tangent.x)})
		simulate_character_step(&authority,input,SIMULATION_DT)
		assert(authority.wallrun.active,"occluded correction must start attached")
		acknowledged:=authority; local:=authority; local.pos-=n*2
		assert(!simulate_character_blocked(local.pos),"both sides of occluded correction must have clear bodies")
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,local)
		for tick in 1..=delay { simulate_character_step(&authority,input,SIMULATION_DT); client_prediction_step(&world.prediction,u32(tick),input) }
		pred:=&world.prediction; before:=pred.predicted_char
		alphas:=[3]f32{0,0.5,1}; old_render,old_eye:[3]vec3
		for alpha,index in alphas {
			old_render[index]=client_prediction_render_pos(pred,alpha)
			old_eye[index]=camera_safe_eye(before,old_render[index]+vec3{0,0,character_eye_height(before)})
		}
		packet:=movement_test_snapshot(acknowledged,0); buffer:[MAX_PACKET_SIZE]u8
		nbytes:=serialize_server_snapshot(&packet,buffer[:]); decoded,ok:=deserialize_server_snapshot(buffer[:nbytes]); assert(ok)
		world.local_time=f64(delay)*f64(SIMULATION_DT); client_world_apply_snapshot(world,&decoded)
		p:=pred.predicted_char; distance:=len_vec3(before.pos-p.pos); max_distance=max(max_distance,distance)
		valid:=distance>1 && distance<MOVEMENT_CAMERA.correction_limit && !pred.teleported && pred.mispredict_count==1
		valid=valid && len_vec3(p.pos-authority.pos)<0.00001 && len_vec3(p.vel-authority.vel)<0.00001 && p.wallrun==authority.wallrun && p.hop==authority.hop && p.slide==authority.slide
		for alpha,index in alphas {
			desired:=client_prediction_render_pos(pred,alpha)+vec3{0,0,character_eye_height(p)}
			eye:=camera_safe_eye(p,desired)
			valid=valid && len_vec3(client_prediction_render_pos(pred,alpha)-old_render[index])<0.00001 && world_point_free(eye,MOVEMENT_CAMERA.clearance) && box_local(b,eye).x>=0.5+MOVEMENT_CAMERA.clearance-0.00001
			if len_vec3(eye-desired)>1 { clipped+=1 }
			max_eye_jump=max(max_eye_jump,len_vec3(eye-old_eye[index]))
		}
		for frame in 0..<120 {
			client_prediction_decay_offset(pred,1.0/120)
			desired:=client_prediction_render_pos(pred,1)+vec3{0,0,character_eye_height(p)}; eye:=camera_safe_eye(p,desired)
			valid=valid && world_point_free(eye,MOVEMENT_CAMERA.clearance) && box_local(b,eye).x>=0.5+MOVEMENT_CAMERA.clearance-0.00001 && pred.predicted_char==p
			if frame==119 && eye==desired { released+=1 }
		}
		if !valid { failures+=1 }; cases+=1
	} } } }
	fmt.printf("[Occluded corrections] cases=%d failures=%d clipped_alphas=%d released=%d max_distance=%.6f max_eye_jump=%.6f\n",cases,failures,clipped,released,max_distance,max_eye_jump)
	expect(cases==288 && failures==0,"occluded authoritative corrections replay exact movement and keep every sampled eye on the authoritative wall side")
	expect(clipped==cases*3 && released==cases,"occluded correction offsets are constrained despite raw interpolation continuity and release after decay")
}

test_correction_budget :: proc() {
	initial:=runner(); initial.vel={8,0,0}
	distances:=[3]f32{MOVEMENT_CAMERA.correction_limit-0.01,MOVEMENT_CAMERA.correction_limit,MOVEMENT_CAMERA.correction_limit+0.01}
	for distance in distances {
		pred:=Client_Prediction{}; client_prediction_reconcile(&pred,0,initial)
		server:=initial; server.pos.x+=distance
		client_prediction_reconcile(&pred,0,server)
		if distance<=MOVEMENT_CAMERA.correction_limit {
			expect(!pred.teleported && len_vec3(client_prediction_render_pos(&pred,1)-initial.pos)<0.00001 && abs(len_vec3(pred.smooth_offset)-distance)<0.00001,"corrections through the inclusive visual budget preserve render position")
		} else {
			expect(pred.teleported && pred.smooth_offset==vec3{} && pred.prev_char.pos==server.pos && client_prediction_render_pos(&pred,0)==server.pos,"corrections beyond the budget retain the existing hard-snap behavior")
		}
	}
	pred:=Client_Prediction{}; client_prediction_reconcile(&pred,0,initial)
	server:=initial; bounded:=true
	for _ in 0..<8 {
		server.pos.x-=0.8; client_prediction_reconcile(&pred,0,server)
		bounded=bounded && len_vec3(pred.smooth_offset)<=MOVEMENT_CAMERA.correction_limit+0.000001 && !pred.teleported && pred.predicted_char.vel==initial.vel
		client_prediction_decay_offset(&pred,1.0/120)
	}
	expect(bounded,"repeated ordinary corrections retain a bounded accumulated offset without changing physical velocity")
	pred.smooth_offset={0.0005,0,0}; before:=pred.smooth_offset
	client_prediction_decay_offset(&pred,0); client_prediction_decay_offset(&pred,-0.1)
	expect(pred.smooth_offset==before,"non-positive render time cannot grow or erase even a tiny correction offset")
	partitions:=[4]int{1,2,12,24}; expected:=f32(1.7)*math.exp(-0.1*MOVEMENT_CAMERA.correction_rate)
	for count in partitions {
		pred.smooth_offset={1.7,0,0}
		for _ in 0..<count { client_prediction_decay_offset(&pred,0.1/f32(count)) }
		expect(abs(pred.smooth_offset.x-expected)<0.000002,"authoritative correction decay is consistent across render-frame partitions")
	}
}
