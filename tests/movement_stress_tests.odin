package main

import "core:math"
import "core:fmt"

test_movement_stress :: proc() {
	angles:=[6]f32{0,0.2,0.7853982,1.1,1.5707963,-0.7}
	sides:=[2]f32{-1,1}
	speeds:=[3]f32{4.1,10,30}
	rises:=[3]f32{-25,0,20}
	approaches:=[2]f32{0.1,0.7}
	cases,ticks,wall_ticks,slide_ticks,wall_jumps,sustained:int
	wire_cases,wire_ticks:int
	for angle in angles {
		for side in sides {
			for speed in speeds {
				for rise in rises {
					for approach in approaches {
						test_map()
						tangent:=vec3{math.cos(angle),math.sin(angle),0}
						normal:=vec3{-tangent.y,tangent.x,0}*side
						world_solid_boxes[0]={center={0,0,10},half={50,0.5,10},yaw=angle}
						world_solid_boxes[1]={center=normal*5+vec3{0,0,10},half={50,0.5,10},yaw=angle}
						c:=runner()
						c.pos=normal*(0.5+CHARACTER_RADIUS_M+abs(normal.x)*CHARACTER_RADIUS_M*0.7+0.02)+vec3{0,0,3}
						c.vel=(tangent*math.sqrt(1-approach*approach)-normal*approach)*speed+vec3{0,0,rise}
						assert(!simulate_character_blocked(c.pos),"stress fixture must start clear")
						cases+=1
						wire:=cases%17==1
						world:=&movement_wire_world
						history:[32]Character_State
						buf:[MAX_PACKET_SIZE]u8
						if wire {
							world^={}; world.local_entity_id=1
							client_prediction_reconcile(&world.prediction,0,c)
							history[0]=c; wire_cases+=1
						}
						for tick in 0..<240 {
							phase:=(tick+cases%17)%90
							i:=Input_State{move_fwd=1,sprint=true,yaw=angle-side*0.12}
							if tick>=10 {
								i.yaw=c.wallrun.active ? angle : angle+(tick/30%2==0 ? 0.65 : -0.65)
								i.move_fwd=phase>=70 && phase<76 ? 0 : (phase>=60 && phase<67 ? -1 : 1)
								i.jump=tick%37==5 || (c.wallrun.active && c.wallrun.ticks>=15 && tick%2==0)
								i.crouch=phase>=50 && phase<76
							}
							i=input_quantize(i)
							sequence:=u32(tick+1)
							if wire {
								packet:=Client_Input_Packet{count=1,newest_tick=sequence}; packet.inputs[0]=i
								n:=serialize_client_input(&packet,buf[:]); decoded,ok:=deserialize_client_input(buf[:n])
								assert(ok && decoded.inputs[0]==i,"stress input must survive the actual wire encoding")
								i=decoded.inputs[0]
							}
							before:=c
							simulate_character_step(&c,i,SIMULATION_DT)
							if wire {
								history[sequence%32]=c
								client_prediction_step(&world.prediction,sequence,i)
								if sequence>6 && sequence%3==0 {
									ack:=sequence-6
									packet:=movement_test_snapshot(history[ack%32],ack)
									n:=serialize_server_snapshot(&packet,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:n])
									assert(ok,"stress snapshot must survive the actual wire encoding")
									world.local_time=f64(sequence)/60
									client_world_apply_snapshot(world,&decoded)
								}
								pred:=world.prediction.predicted_char
								assert(len_vec3(pred.pos-c.pos)<0.00001 && len_vec3(pred.vel-c.vel)<0.00001 && pred.wallrun==c.wallrun && pred.slide==c.slide,"combined movement diverged after serialized snapshot replay")
								assert(world.prediction.mispredict_count==0,"stress replay required a prediction correction")
								wire_ticks+=1
							}
							clear:=!simulate_character_blocked(c.pos,character_height(c))
							finite:=c.pos==c.pos && c.vel==c.vel && len2_vec3(c.pos)<1e8 && len2_vec3(c.vel)<1e6
							bounded:=wallrun_speed(c.vel)<=CHARACTER_MAX_SPEED+0.001 && c.vel.z<=CHARACTER_MAX_RISE+0.001 && c.pos.z>=WORLD_FLOOR_Z
							valid:=(!c.wallrun.active || (!c.on_ground && !c.slide.active && !c.slide.crouched)) &&
							       (!c.slide.active || (c.on_ground && c.slide.crouched)) && c.wallrun.ticks<=WALLRUN.max_ticks
							if !clear || !finite || !bounded || !valid {
								fmt.printf("[Stress failure] case=%d tick=%d angle=%.3f side=%.0f speed=%.1f rise=%.1f approach=%.1f pos=%v previous=%v vel=%v input=%v clear=%v finite=%v bounded=%v valid=%v\n",cases,tick,angle,side,speed,rise,approach,c.pos,before.pos,c.vel,i,clear,finite,bounded,valid)
								assert(false,"combined movement violated a physical/state invariant")
							}
							if before.wallrun.active && c.wallrun.active && c.wallrun.ticks==before.wallrun.ticks+1 {
								assert(abs(wallrun_speed(c.vel)-wallrun_speed(before.vel))<0.005,"sustained stress wall run lost momentum")
								sustained+=1
							}
							if c.wallrun.active { wall_ticks+=1 }
							if c.slide.active { slide_ticks+=1 }
							if before.wallrun.active && !c.wallrun.active && c.vel.z>before.vel.z && i.jump { wall_jumps+=1 }
							ticks+=1
						}
					}
				}
			}
		}
	}
	fmt.printf("[Movement stress] cases=%d ticks=%d wall=%d slide=%d wall_jumps=%d sustained=%d\n",cases,ticks,wall_ticks,slide_ticks,wall_jumps,sustained)
	expect(cases==216 && ticks==51840,"combined movement matrix completes without clipping, invalid state or speed violations")
	expect(wall_ticks>1000 && sustained>1000 && wall_jumps>100 && slide_ticks>500,"stress matrix exercises sustained runs, wall jumps and grounded slides")
	fmt.printf("[Stress replay] cases=%d ticks=%d\n",wire_cases,wire_ticks)
	expect(wire_cases>10 && wire_ticks>3000,"combined movement preserves exact wall/slide state through serialized prediction replay")
}
