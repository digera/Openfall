package main

import "core:math"
import "core:fmt"

test_wall_slide_cycles :: proc() {
	speeds:=[3]f32{8,18,30}; directions:=[2]f32{-1,1}
	cases,route_failures,momentum_failures,replay_failures:int
	for mode in 0..<2 { for orientation in 0..<16 { for speed in speeds { for direction in directions {
		test_map()
		for &b in world_floor_boxes { b={center={0,0,10},half={600,600,10}} }
		for &b in world_solid_boxes { b={center={590,590,5},half={1,1,5}} }
		a:=f32(orientation)*math.PI/8; n:=vec3{math.cos(a),math.sin(a),0}; tangent:=vec3{-n.y,n.x,0}*direction
		world_solid_boxes[0]={center=-n*0.5+vec3{0,0,10},half={0.5,500,10},yaw=a}
		x_offset:f32=abs(n.x)>0.001 ? (n.x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		c:=runner(); c.pos=n*(CHARACTER_RADIUS_M+0.01)+vec3{x_offset,0,3.19}; c.vel=tangent*speed-n*0.2
		world:=&movement_wire_world; world^={}; world.local_entity_id=1
		client_prediction_reconcile(&world.prediction,0,c)
		history:[32]Character_State; history[0]=c; buffer:[MAX_PACKET_SIZE]u8
		phase,entries,wall_jumps,landings,slides,slide_jumps:int
		buffered_hops,held_ground_ticks:int
		highest_ack,reordered,duplicates,dropped:int
		momentum_ok,replay_ok,clear:=true,true,true
		for tick in 1..=1200 {
			wish:=tangent; input:=Input_State{move_fwd=1,crouch=phase!=0}
			switch phase {
			case 0:
				if !c.wallrun.active { wish=tangent-n*0.7 }
				if c.wallrun.active && c.wallrun.ticks>=3 && !c.hop.jump_held { input.jump=true; input.crouch=true; phase=1; wall_jumps+=1 }
			case 1:
				if c.on_ground { phase=2; landings+=1 }
				else if mode==1 && !c.hop.jump_held {
					forecast:=c; next:=Input_State{move_fwd=1,crouch=true,yaw=math.atan2(tangent.y,tangent.x)}
					for _ in 0..<int(HOP_GRACE_TICKS) {
						simulate_character_step(&forecast,input_quantize(next),SIMULATION_DT)
						if forecast.on_ground { input.jump=true; phase=4; break }
					}
				}
			case 2:
				wish=tangent-n*0.7
				input.jump=held_ground_ticks>0
				if held_ground_ticks>0 { held_ground_ticks-=1 }
				// Leave the ground before horizontal travel reaches the hull.
				launch_distance:=CHARACTER_RADIUS_M*1.7+WALLRUN.probe+wallrun_speed(c.vel)*SIMULATION_DT*0.6
				if c.slide.active && c.slide.ticks>=3 && !c.hop.jump_held && held_ground_ticks==0 && dot_vec3(c.pos,n)<launch_distance { input.jump=true; phase=3; slide_jumps+=1 }
			case 3:
				wish=tangent-n*0.7
				if c.wallrun.active { phase=0 }
			case 4:
				input.jump=true
				if c.landing.fall_speed>0 && !c.on_ground && c.vel.z>0 { buffered_hops+=1; phase=5 }
			case 5:
				input.jump=true // held through the next landing: no new press
				if c.on_ground { phase=2; landings+=1; held_ground_ticks=3 }
			}
			input.yaw=math.atan2(wish.y,wish.x); input=input_quantize(input)
			before:=c; pace:=wallrun_speed(c.vel)
			simulate_character_step(&c,input,SIMULATION_DT); client_prediction_step(&world.prediction,u32(tick),input)
			if c.wallrun.active && !before.wallrun.active { entries+=1; momentum_ok=momentum_ok && abs(wallrun_speed(c.vel)-min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED))<0.002 }
			if c.slide.active && !before.slide.active { slides+=1; momentum_ok=momentum_ok && abs(wallrun_speed(c.vel)-min(pace+SLIDE.entry_boost,CHARACTER_MAX_SPEED))<0.002 }
			if before.wallrun.active && input.jump { momentum_ok=momentum_ok && abs(wallrun_speed(c.vel)-min(pace+WALLRUN.jump_boost,CHARACTER_MAX_SPEED))<0.002 }
			if before.slide.active && input.jump && !before.hop.jump_held { momentum_ok=momentum_ok && abs(wallrun_speed(c.vel)-pace)<0.001 }
			if before.slide.active && c.slide.active && c.hop.buffer_ticks==0 { momentum_ok=momentum_ok && abs(wallrun_speed(c.vel)-(pace-SLIDE.drag*SIMULATION_DT))<0.002 }
			if c.landing.fall_speed>0 && !c.on_ground { momentum_ok=momentum_ok && !c.slide.active && abs(wallrun_speed(c.vel)-pace)<0.001 }
			clear=clear && !simulate_character_blocked(c.pos,character_height(c)) && world_point_free(character_eye_position(c),MOVEMENT_CAMERA.clearance)
			history[tick%32]=c
			if tick>18 && tick%3==0 && tick%30!=0 {
				delays:=[3]int{3,18,6}; ack:=tick-delays[(tick/3)%3]
				if ack<highest_ack { reordered+=1 }; highest_ack=max(highest_ack,ack)
				packet:=movement_test_snapshot(history[ack%32],u32(ack))
				nbytes:=serialize_server_snapshot(&packet,buffer[:]); decoded,ok:=deserialize_server_snapshot(buffer[:nbytes]); assert(ok)
				world.local_time=f64(tick)*f64(SIMULATION_DT); client_world_apply_snapshot(world,&decoded)
				if tick%15==0 { client_world_apply_snapshot(world,&decoded); duplicates+=1 }
			}
			if tick>18 && tick%30==0 { dropped+=1 }
			p:=world.prediction.predicted_char
			replay_ok=replay_ok && len_vec3(p.pos-c.pos)<0.00001 && len_vec3(p.vel-c.vel)<0.00001 && p.wallrun==c.wallrun && p.hop==c.hop && p.slide==c.slide
			if wall_jumps>=4 && landings>=4 && c.slide.active { break }
		}
		if entries!=4 || wall_jumps!=4 || landings!=4 || slides!=4 || slide_jumps!=3 || !clear || buffered_hops!=(mode==1 ? 4 : 0) {
			if route_failures<8 { fmt.printf("cycle failure mode=%d angle=%d speed=%.1f dir=%.0f phase=%d entries=%d walls=%d landings=%d slides=%d slide_jumps=%d buffered=%d clear=%v pos=%v\n",mode,orientation,speed,direction,phase,entries,wall_jumps,landings,slides,slide_jumps,buffered_hops,clear,c.pos) }
			route_failures+=1
		}
		if !momentum_ok { momentum_failures+=1 }; if !replay_ok || world.prediction.mispredict_count!=0 || reordered==0 || duplicates==0 || dropped==0 { replay_failures+=1 }; cases+=1
	} } } }
	fmt.printf("[Wall slide cycles] cases=%d route_failures=%d momentum_failures=%d replay_failures=%d\n",cases,route_failures,momentum_failures,replay_failures)
	expect(cases==192 && route_failures==0,"physical routes repeatedly connect wall runs crouched landings slides and buffered hops while held jump cannot auto-hop")
	expect(momentum_failures==0,"every repeated wall and slide entry or jump preserves its specified momentum")
	expect(replay_failures==0,"sustained wall-slide routes replay exact momentum stance and timers through delayed missing duplicate and reordered snapshots")
}
