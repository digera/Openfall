package main

import "core:fmt"
import "core:os"
import "core:math"

// Explicit build-only smoke harness. It uses the real network handshake,
// shared movement, prediction, rendering, HUD and camera. The explicit fast ore
// fixture seeds capped entry speed on both endpoints; all later motion uses
// ordinary physics. Never enabled in a normal playable build.
WALLRUN_AUTOPLAY :: #config(WALLRUN_AUTOPLAY, false)
#assert(!WALLRUN_AUTOPLAY || WALLRUN_COURSE)
#assert(!WALLRUN_ORE_BREAK_DEMO || WALLRUN_AUTOPLAY)
#assert(!WALLRUN_ORE_FAST_DEMO || WALLRUN_AUTOPLAY)
WALLRUN_ORE_INPUT_DEMO :: #config(WALLRUN_ORE_INPUT_DEMO,false)
#assert(!WALLRUN_ORE_INPUT_DEMO || (WALLRUN_AUTOPLAY && WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO && !WALLRUN_ORE_SEAM_DEMO && !WALLRUN_ORE_CHAIN_DEMO))
WALLRUN_ORE_JUMP_TIMING :: #config(WALLRUN_ORE_JUMP_TIMING,0) // 0 next tick, 1 last grace, 2 expired, 3 simultaneous
#assert(WALLRUN_ORE_JUMP_TIMING>=0 && WALLRUN_ORE_JUMP_TIMING<=3)
#assert(WALLRUN_ORE_JUMP_TIMING==0 || WALLRUN_ORE_INPUT_DEMO)
when !WALLRUN_ORE_INPUT_DEMO && !WALLRUN_ORE_REVERSE_DEMO && (WALLRUN_ORE_FAST_DEMO || WALLRUN_ORE_SEAM_DEMO) {
	WALLRUN_ORE_REQUIRED_TICKS :: 24
} else { WALLRUN_ORE_REQUIRED_TICKS :: 3 }
WALLRUN_REMOTE_GAPS :: #config(WALLRUN_REMOTE_GAPS, false)
#assert(!WALLRUN_REMOTE_GAPS || WALLRUN_AUTOPLAY)
WALLRUN_STALE_OWNER :: #config(WALLRUN_STALE_OWNER,false)
#assert(!WALLRUN_STALE_OWNER || WALLRUN_AUTOPLAY)
demo_stale_snapshot: Server_Snapshot_Packet
demo_stale_captured,demo_stale_injected: bool
demo_stale_age: u32
WALLRUN_BEND_INPUT_DEMO :: #config(WALLRUN_BEND_INPUT_DEMO,false)
#assert(!WALLRUN_BEND_INPUT_DEMO || (WALLRUN_AUTOPLAY && WALLRUN_GEOMETRY_DEMO==4))
WALLRUN_BEND_JUMP_DEMO :: #config(WALLRUN_BEND_JUMP_DEMO,false)
#assert(!WALLRUN_BEND_JUMP_DEMO || (WALLRUN_AUTOPLAY && WALLRUN_GEOMETRY_DEMO==4 && !WALLRUN_BEND_INPUT_DEMO))
demo_bend_action_tick: int
demo_bend_input_released: bool
demo_bend_action_normal: vec3
demo_bend_action_speed: f32
demo_peer_dropped, demo_peer_extrap_ticks: int
demo_ticks: int
demo_wall_ticks: int
demo_entries: int
demo_previous: bool
demo_chains: int
demo_wall_jumps: int
demo_landed_since_entry: bool
demo_last_normal: vec3
demo_slide_ticks: int
demo_tunnel_ticks: int
demo_tunnel_blocked_stand: int
demo_tunnel_cleared: bool
demo_geometry_exit: bool
demo_geometry_bend: bool
demo_segment_early: bool
demo_ore_entry_speed: f32
demo_ore_turn: f32
demo_ore_seam_crossed: bool
demo_ore_curve_ticks: int
demo_ore_input_tick: int
demo_ore_input_normal,demo_ore_input_velocity,demo_ore_input_position: vec3
demo_ore_input_wall_ticks: u8
demo_ore_input_yaw: f32
demo_ore_input_released: bool
demo_ore_destroyed_seen: bool
demo_bend_entry_speed, demo_bend_min_speed: f32
demo_last_wall_ticks: u8
demo_peer_seen, demo_peer_crouched, demo_peer_sliding, demo_peer_pose_smoothed: bool
demo_peer_unsafe_pose: int

wallrun_demo_input :: proc(gc: ^Game_Client) -> Input_State {
	when WALLRUN_SLIDE_CYCLE_COURSE {
		if !gc.client_world.prediction.initialized { return {} }
	}
	demo_ticks += 1
	c := gc.client_world.prediction.predicted_char
	for remote in gc.client_world.remote_entities {
		if remote.active {
			if remote.count>1 && client_world_render_tick(&gc.client_world)>f64(remote.ticks[0])+MOVEMENT_REMOTE.max_extrap_ticks { demo_peer_extrap_ticks+=1 }
			demo_peer_seen=true
			demo_peer_crouched=demo_peer_crouched || remote.display_state.slide.crouched
			demo_peer_sliding=demo_peer_sliding || remote.display_state.slide.active
			if remote.display_state.active && !remote.display_state.dead && simulate_character_blocked(remote.display_state.pos,character_height(remote.display_state)) {
				demo_peer_unsafe_pose+=1
			}
		}
	}
	when WALLRUN_TUNNEL_DEMO { return wallrun_demo_tunnel(gc,c) }
	when WALLRUN_SLIDE_CYCLE_COURSE { return wallrun_demo_slide_cycle(gc,c) }
	when WALLRUN_ORE_CHAIN_DEMO { return wallrun_demo_ore_chain(gc,c) }
	when WALLRUN_GEOMETRY_DEMO>0 { return wallrun_demo_geometry(gc,c) }
	if c.slide.active { demo_slide_ticks += 1 }
	if c.on_ground && demo_entries > 0 { demo_landed_since_entry = true }
	if c.wallrun.active {
		demo_wall_ticks += 1
		if !demo_previous {
			if demo_entries > 0 && !demo_landed_since_entry { demo_chains += 1 }
			demo_entries += 1
			demo_landed_since_entry = false
			demo_last_normal = c.wallrun.normal
			fmt.printf("[Wallrun demo] entry %d: speed %.2f normal %.2f %.2f\n", demo_entries, wallrun_speed(c.vel), c.wallrun.normal.x, c.wallrun.normal.y)
		}
	}
	demo_previous = c.wallrun.active
	if demo_ticks % 60 == 0 && demo_ticks <= 240 {
		fmt.printf("[Wallrun demo] tick %d pos %.2f %.2f %.2f vel %.2f %.2f %.2f grounded %v\n",demo_ticks,c.pos.x,c.pos.y,c.pos.z,c.vel.x,c.vel.y,c.vel.z,c.on_ground)
	}
	if demo_ticks >= 600 {
		fmt.printf("[Wallrun demo] ticks=%d wall_ticks=%d entries=%d chains=%d jumps=%d slide_ticks=%d\n", demo_ticks, demo_wall_ticks, demo_entries, demo_chains, demo_wall_jumps,demo_slide_ticks)
		wallrun_demo_report_peers()
		client_cleanup()
		os.exit(demo_wall_ticks > 10 && demo_chains > 0 && demo_wall_jumps > 0 && demo_slide_ticks>0 ? 0 : 1)
	}
	yaw: f32 = -0.12
	if demo_entries > 0 && !c.on_ground { yaw = demo_last_normal.y > 0 ? 0.6 : -0.6 }
	if c.wallrun.active { yaw = 0 }
	jump := demo_ticks == 30 || demo_ticks == 360 || (c.wallrun.active && c.wallrun.ticks >= 18)
	if jump && c.wallrun.active { demo_wall_jumps += 1 }
	gc.view_yaw = yaw
	gc.view_pitch = 0
	return {move_fwd=1, sprint=true, yaw=yaw, jump=jump,crouch=(demo_ticks>=20 && demo_ticks<=30) || (demo_ticks>=330 && demo_ticks<=360)}
}

wallrun_demo_tunnel :: proc(gc: ^Game_Client, c: Character_State) -> Input_State {
	if c.slide.active { demo_slide_ticks+=1 }
	under:=c.pos.x>37.4 && c.pos.x<46.6
	if under && c.slide.crouched { demo_tunnel_ticks+=1 }
	if under && demo_ticks>70 && c.slide.crouched { demo_tunnel_blocked_stand+=1 }
	if c.pos.x>48 && !c.slide.crouched { demo_tunnel_cleared=true }
	if simulate_character_blocked(c.pos,character_height(c)) && gc.client_world.prediction.initialized {
		fmt.eprintln("[Tunnel demo] physical hull penetrated geometry")
		client_cleanup(); os.exit(1)
	}
	if demo_ticks>=600 {
		fmt.printf("[Tunnel demo] ticks=%d slide=%d under=%d refused_stand=%d cleared=%v\n",demo_ticks,demo_slide_ticks,demo_tunnel_ticks,demo_tunnel_blocked_stand,demo_tunnel_cleared)
		wallrun_demo_report_peers()
		client_cleanup()
		os.exit(demo_slide_ticks>0 && demo_tunnel_ticks>10 && demo_tunnel_blocked_stand>10 && demo_tunnel_cleared ? 0 : 1)
	}
	gc.view_yaw=0; gc.view_pitch=0
	return {move_fwd=1,sprint=true,yaw=0,crouch=demo_ticks>=20 && demo_ticks<=70}
}

wallrun_demo_geometry :: proc(gc: ^Game_Client, c: Character_State) -> Input_State {
	if gc.client_world.prediction.initialized {
		assert(!simulate_character_blocked(c.pos,character_height(c)),"geometry demo physical hull penetrated")
	}
	when WALLRUN_ORE_BREAK_DEMO {
		if g_towers!=nil && g_towers.towers[0].live_count==0 && !demo_ore_destroyed_seen {
			assert(demo_entries==1 && !c.wallrun.active && c.wallrun.grace_ticks>0,"authoritative ore removal must arrive with a usable departure grace window")
			demo_ore_destroyed_seen=true
		}
		if demo_ore_destroyed_seen && !demo_geometry_exit && c.vel.z>0 && c.wallrun.grace_ticks==0 {
			assert(dot_vec3(c.vel,c.wallrun.locked_normal)>1,"destroyed ore grace jump must push outward")
			demo_geometry_exit=true
			fmt.printf("[Ore break demo] authoritative_removal=true grace_jump=true speed=%.3f\n",wallrun_speed(c.vel))
		}
	}
	when WALLRUN_BEND_INPUT_DEMO {
		if demo_bend_action_tick>0 && demo_ticks>demo_bend_action_tick && !demo_bend_input_released {
			assert(!c.wallrun.active && c.wallrun.grace_ticks>0,"new-face outward input must release on its first tick")
			assert(wallrun_speed(c.vel)>=demo_bend_action_speed-0.01,"new-face release must preserve speed")
			assert(dot_vec3(c.wallrun.normal,demo_bend_action_normal)>0.999,"grace must retain the present contact normal")
			demo_bend_input_released=true
		}
		if demo_bend_input_released && demo_ticks>demo_bend_action_tick+1 && !demo_geometry_exit {
			assert(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.z>0 && dot_vec3(c.vel,demo_bend_action_normal)>1,"new-face departure must permit an outward grace jump")
			demo_geometry_exit=true
			fmt.printf("[Bend input] immediate_release=true grace_jump=true speed=%.3f\n",wallrun_speed(c.vel))
		}
	}
	when WALLRUN_ORE_INPUT_DEMO {
		delay:=wallrun_demo_ore_jump_delay()
		if delay>0 && demo_ore_input_tick>0 && demo_ticks==demo_ore_input_tick+1 {
			assert(!c.wallrun.active && c.wallrun.grace_ticks==WALLRUN.grace_ticks && c.wallrun.lock_ticks==WALLRUN.lock_ticks && c.wallrun.ticks==demo_ore_input_wall_ticks+1,"curved input must release within its first sweep tick")
			assert(dot_vec3(c.wallrun.normal,demo_ore_input_normal)>0.9999,"curved release must retain the substep contact normal")
			assert(wallrun_speed(c.vel-demo_ore_input_velocity)<0.002 && wallrun_speed(c.pos-(demo_ore_input_position+demo_ore_input_velocity*SIMULATION_DT))<0.002,"curved release must keep velocity and all remaining travel")
			demo_ore_input_released=true
		}
		if demo_ore_input_released && demo_ticks>demo_ore_input_tick+1 && demo_ticks<=demo_ore_input_tick+delay {
			expected_grace:=max(int(WALLRUN.grace_ticks)-(demo_ticks-demo_ore_input_tick-1),0)
			assert(!c.wallrun.active && int(c.wallrun.grace_ticks)==expected_grace && c.hop.buffer_ticks==0,"waiting must count grace down once per tick without another attachment")
		}
		if demo_ore_input_tick>0 && demo_ticks==demo_ore_input_tick+delay+1 {
			if delay<=int(WALLRUN.grace_ticks) {
				assert(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.hop.buffer_ticks==0 && c.vel.z>0,"curved input jump must launch once while valid")
				assert(dot_vec3(c.wallrun.locked_normal,demo_ore_input_normal)>0.9999 && dot_vec3(c.vel,demo_ore_input_normal)>wallrun_speed(c.vel)*0.5,"curved jump must push from its actual launch face")
				assert(wallrun_speed(c.vel)>=min(wallrun_speed(demo_ore_input_velocity)+WALLRUN.jump_boost,CHARACTER_MAX_SPEED)-0.01,"curved input jump must retain momentum")
				if delay==0 { assert(c.wallrun.ticks==demo_ore_input_wall_ticks,"simultaneous jump must precede wall time or curved following") }
			} else {
				assert(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.hop.buffer_ticks==HOP_GRACE_TICKS+1 && c.vel.z<0,"expired grace must preserve the ordinary jump buffer without launching")
				assert(abs(wallrun_speed(c.vel)-wallrun_speed(demo_ore_input_velocity))<0.01,"expired jump must not boost horizontal speed")
			}
			demo_geometry_exit=true
			fmt.printf("[Ore input] delay=%d released=%v launched=%v expired=%v current_normal=true speed=%.3f\n",delay,demo_ore_input_released,delay<=int(WALLRUN.grace_ticks),delay>int(WALLRUN.grace_ticks),wallrun_speed(c.vel))
		}
	}
	when WALLRUN_BEND_JUMP_DEMO {
		if demo_bend_action_tick>0 && demo_ticks>demo_bend_action_tick && !demo_geometry_exit {
			assert(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.z>0,"jump on the face transition must launch immediately")
			assert(dot_vec3(c.wallrun.locked_normal,demo_bend_action_normal)>0.999,"bend jump must lock the present face")
			assert(dot_vec3(c.vel,demo_bend_action_normal)>1 && wallrun_speed(c.vel)>=demo_bend_action_speed+WALLRUN.jump_boost-0.01,"bend jump must carry momentum outward")
			demo_geometry_exit=true
			fmt.printf("[Bend jump] current_face=true immediate_launch=true speed=%.3f\n",wallrun_speed(c.vel))
		}
	}
	if c.wallrun.active {
		demo_wall_ticks+=1
		when WALLRUN_ORE_FAST_DEMO {
			if demo_previous {
				n:=c.wallrun.normal
				demo_ore_turn+=abs(math.atan2(demo_last_normal.x*n.y-demo_last_normal.y*n.x,dot_vec3(demo_last_normal,n)))
			}
		}
		demo_last_normal=c.wallrun.normal
		demo_last_wall_ticks=c.wallrun.ticks
		if !demo_previous {
			demo_entries+=1
			when WALLRUN_GEOMETRY_DEMO==4 { demo_bend_entry_speed=wallrun_speed(c.vel); demo_bend_min_speed=demo_bend_entry_speed }
			when WALLRUN_GEOMETRY_DEMO==5 {
				if demo_entries==2 { demo_segment_early=c.wallrun.lock_ticks>0 && c.wallrun.surface==13 }
			}
			when WALLRUN_GEOMETRY_DEMO==6 {
				assert(c.wallrun.surface==(WALLRUN_ORE_REVERSE_DEMO ? 15 : u8(NUM_SOLID_BOXES+1)) && g_towers!=nil && tower_core_exposed(&g_towers.towers[0]),"ore demo must attach to its expected first face")
				assert(len_vec3(vec3{c.pos.x+62,c.pos.y+72,0})<2,"ore demo contact must be beside the course core")
				demo_ore_entry_speed=wallrun_speed(c.vel)
				when WALLRUN_ORE_FAST_DEMO { assert(abs(demo_ore_entry_speed-CHARACTER_MAX_SPEED)<0.01,"fast ore fixture must enter at the movement speed cap") }
			}
			fmt.printf("[Geometry demo] entry route=%d speed=%.2f normal=%.3f %.3f\n",WALLRUN_GEOMETRY_DEMO,wallrun_speed(c.vel),c.wallrun.normal.x,c.wallrun.normal.y)
			when WALLRUN_GEOMETRY_DEMO==1 { assert(abs(c.wallrun.normal.x)>0.45 && abs(c.wallrun.normal.y)>0.8,"expected rotated wall normal") }
		}
		when WALLRUN_GEOMETRY_DEMO==4 {
			demo_bend_min_speed=min(demo_bend_min_speed,wallrun_speed(c.vel))
			if c.pos.x> -32 && c.wallrun.normal.x>0.1 { demo_geometry_bend=true }
		}
		when WALLRUN_ORE_FAST_DEMO {
			assert(abs(wallrun_speed(c.vel)-demo_ore_entry_speed)<0.01,"fast curved traversal must retain speed on every attached tick")
		}
		when WALLRUN_ORE_SEAM_DEMO {
			assert(demo_entries==1 && c.wallrun.ticks==u8(demo_wall_ticks) && c.wallrun.lock_ticks==0 && c.wallrun.grace_ticks==0,"ore seam must retain one uninterrupted run")
			assert(abs(wallrun_speed(c.vel)-demo_ore_entry_speed)<0.01,"ore seam must neither lose speed nor add an entry boost")
			when WALLRUN_ORE_REVERSE_DEMO { if c.wallrun.surface==u8(NUM_SOLID_BOXES+1) { demo_ore_curve_ticks+=1 } }
			if c.wallrun.surface==(WALLRUN_ORE_REVERSE_DEMO ? u8(NUM_SOLID_BOXES+1) : 15) && !demo_ore_seam_crossed {
				demo_ore_seam_crossed=true
				fmt.printf("[Ore seam] reverse=%v crossed=true wall_tick=%d speed=%.3f\n",WALLRUN_ORE_REVERSE_DEMO,c.wallrun.ticks,wallrun_speed(c.vel))
			}
		}
	}
	if demo_previous && !c.wallrun.active {
		when WALLRUN_GEOMETRY_DEMO==1 {
			demo_geometry_exit=demo_geometry_exit || (c.vel.z>0 && dot_vec3(c.vel,demo_last_normal)>1)
		} else when WALLRUN_GEOMETRY_DEMO==2 {
			demo_geometry_exit=demo_geometry_exit || (!c.on_ground && c.pos.x>46.2 && c.wallrun.grace_ticks>0 && demo_last_wall_ticks<WALLRUN.max_ticks)
		} else when WALLRUN_GEOMETRY_DEMO==4 {
			when !WALLRUN_BEND_INPUT_DEMO && !WALLRUN_BEND_JUMP_DEMO {
				demo_geometry_exit=demo_geometry_exit || (demo_geometry_bend && demo_entries==1 && c.vel.z>0 && dot_vec3(c.vel,demo_last_normal)>1 && demo_bend_min_speed>=demo_bend_entry_speed-0.1)
			}
		} else when WALLRUN_GEOMETRY_DEMO==5 {
			demo_geometry_exit=demo_geometry_exit || (demo_segment_early && demo_entries==2 && c.vel.z>0 && dot_vec3(c.vel,demo_last_normal)>1)
		} else when WALLRUN_GEOMETRY_DEMO==6 {
			when !WALLRUN_ORE_BREAK_DEMO && !WALLRUN_ORE_INPUT_DEMO {
				demo_geometry_exit=demo_geometry_exit || (demo_entries==1 && demo_wall_ticks>=WALLRUN_ORE_REQUIRED_TICKS && (!WALLRUN_ORE_SEAM_DEMO || demo_ore_seam_crossed) && (!WALLRUN_ORE_REVERSE_DEMO || demo_ore_curve_ticks>=3) && c.vel.z>0 && dot_vec3(c.vel,demo_last_normal)>1 && wallrun_speed(c.vel)>=min(demo_ore_entry_speed+WALLRUN.jump_boost,CHARACTER_MAX_SPEED)-0.01)
			}
		} else {
			demo_geometry_exit=demo_geometry_exit || (c.pos.y> -41 && wallrun_speed(c.vel)<0.2)
		}
		fmt.printf("[Geometry demo] exit route=%d pos=%.2f %.2f %.2f speed=%.2f grace=%d verified=%v\n",WALLRUN_GEOMETRY_DEMO,c.pos.x,c.pos.y,c.pos.z,wallrun_speed(c.vel),c.wallrun.grace_ticks,demo_geometry_exit)
	}
	demo_previous=c.wallrun.active
	if demo_ticks>=600 {
		when WALLRUN_ORE_FAST_DEMO {
			fmt.printf("[Ore fast] entry_speed=%.3f normal_turn=%.3f wall_ticks=%d\n",demo_ore_entry_speed,demo_ore_turn,demo_wall_ticks)
			when !WALLRUN_ORE_SEAM_DEMO && !WALLRUN_ORE_INPUT_DEMO { assert(demo_ore_turn>=2*math.PI,"fast ore course must complete a full curved circuit") }
		}
		when WALLRUN_GEOMETRY_DEMO==4 { fmt.printf("[Geometry bend] crossed=%v entry_speed=%.3f min_speed=%.3f\n",demo_geometry_bend,demo_bend_entry_speed,demo_bend_min_speed) }
		when WALLRUN_GEOMETRY_DEMO==5 { fmt.printf("[Geometry segments] second_during_lock=%v entries=%d\n",demo_segment_early,demo_entries) }
		fmt.printf("[Geometry demo] ticks=%d route=%d wall_ticks=%d entries=%d exit=%v\n",demo_ticks,WALLRUN_GEOMETRY_DEMO,demo_wall_ticks,demo_entries,demo_geometry_exit)
		wallrun_demo_report_peers()
		minimum_wall_ticks:=WALLRUN_GEOMETRY_DEMO==6 ? WALLRUN_ORE_REQUIRED_TICKS : 11
		client_cleanup(); os.exit(demo_wall_ticks>=minimum_wall_ticks && demo_geometry_exit ? 0 : 1)
	}
	base_yaw:f32=0
	when WALLRUN_GEOMETRY_DEMO==1 { base_yaw=PI_F32/6 }
	when WALLRUN_GEOMETRY_DEMO==3 { base_yaw=PI_F32/2 }
	when WALLRUN_GEOMETRY_DEMO==4 { if c.pos.x> -35 { base_yaw= -0.14 } }
	yaw:=c.wallrun.active ? base_yaw : base_yaw-0.1
	jump:=demo_ticks==12
	when WALLRUN_GEOMETRY_DEMO==1 { jump=jump || (c.wallrun.active && c.wallrun.ticks>=30) }
	when WALLRUN_GEOMETRY_DEMO==4 && !WALLRUN_BEND_INPUT_DEMO && !WALLRUN_BEND_JUMP_DEMO { jump=jump || (c.wallrun.active && c.pos.x> -30) }
	when WALLRUN_GEOMETRY_DEMO==5 { jump=jump || (c.wallrun.active && demo_entries==2 && c.wallrun.ticks>=18) }
	when WALLRUN_GEOMETRY_DEMO==6 {
		yaw=c.wallrun.active ? PI_F32/2 : PI_F32/2+0.1
		when WALLRUN_ORE_REVERSE_DEMO { yaw= -PI_F32/2-0.1 }
		jump=c.wallrun.active && c.wallrun.ticks>=3
		when WALLRUN_ORE_FAST_DEMO || WALLRUN_ORE_SEAM_DEMO {
			if c.wallrun.active { yaw=math.atan2(c.vel.y,c.vel.x) }
			jump=c.wallrun.active && (WALLRUN_ORE_REVERSE_DEMO ? demo_ore_curve_ticks>=3 : c.wallrun.ticks>=24) && (!WALLRUN_ORE_SEAM_DEMO || demo_ore_seam_crossed)
		}
		when WALLRUN_ORE_BREAK_DEMO { jump=demo_ore_destroyed_seen && c.wallrun.grace_ticks>0 }
	}
	when WALLRUN_BEND_INPUT_DEMO || WALLRUN_BEND_JUMP_DEMO {
		if c.wallrun.active && demo_bend_action_tick==0 {
			n,id,found:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
			n=wallrun_face_normal(c.pos,n,wallrun_wish({move_fwd=1,yaw=base_yaw}),id)
			match:=dot_vec3(n,c.wallrun.normal)
			if found && match>=WALLRUN.normal_match && match<0.999 {
				when WALLRUN_BEND_INPUT_DEMO {
					middle:=norm_vec3(n+c.wallrun.normal)
					wish:=middle*WALLRUN.leave_input+vec3{middle.y,-middle.x,0}*math.sqrt(1-WALLRUN.leave_input*WALLRUN.leave_input)
					assert(dot_vec3(wish,c.wallrun.normal)<WALLRUN.leave_input && dot_vec3(wish,n)>WALLRUN.leave_input,"live bend fixture must distinguish previous and present face input")
					yaw=math.atan2(wish.y,wish.x)
				} else { jump=true }
				demo_bend_action_tick=demo_ticks; demo_bend_action_normal=n; demo_bend_action_speed=wallrun_speed(c.vel)
			}
		}
		if demo_bend_input_released && !demo_geometry_exit { jump=true }
	}
	when WALLRUN_ORE_INPUT_DEMO {
		jump=false
		if c.wallrun.active {
			yaw=math.atan2(c.vel.y,c.vel.x)
			if demo_ore_input_tick==0 && c.wallrun.ticks>=3 {
				candidate,normal,velocity,found:=wallrun_ore_input_candidate(c)
				if found {
					yaw=candidate.yaw; demo_ore_input_yaw=yaw
					demo_ore_input_tick=demo_ticks; demo_ore_input_wall_ticks=c.wallrun.ticks
					demo_ore_input_normal=normal; demo_ore_input_velocity=velocity; demo_ore_input_position=c.pos
					if wallrun_demo_ore_jump_delay()==0 {
						opening,_,contact:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
						assert(contact); demo_ore_input_normal=opening; jump=true
					}
				}
			}
		}
		if demo_ore_input_tick>0 && demo_ticks>demo_ore_input_tick {
			yaw=demo_ore_input_yaw
			jump=demo_ticks==demo_ore_input_tick+wallrun_demo_ore_jump_delay()
		}
	}
	gc.view_yaw=yaw; gc.view_pitch=0
	forward:f32=1
	when WALLRUN_ORE_SEAM_DEMO || WALLRUN_ORE_INPUT_DEMO { if demo_geometry_exit { forward=0 } }
	when WALLRUN_ORE_INPUT_DEMO { if demo_ore_input_tick>0 && demo_ticks>demo_ore_input_tick { forward=0 } }
	return {move_fwd=forward,sprint=true,yaw=yaw,jump=jump}
}

wallrun_demo_ore_jump_delay :: proc() -> int {
	when WALLRUN_ORE_JUMP_TIMING==1 { return int(WALLRUN.grace_ticks) }
	when WALLRUN_ORE_JUMP_TIMING==2 { return int(WALLRUN.grace_ticks)+1 }
	when WALLRUN_ORE_JUMP_TIMING==3 { return 0 }
	return 1
}

wallrun_demo_report_peers :: proc() {
	when WALLRUN_CAMERA_CLEARANCE { assert(demo_camera_frame==240,"live camera fixture must render every clearance and release phase") }
	when WALLRUN_OWNER_CORRECTION { assert(demo_owner_error_injected && demo_owner_error_corrected,"live wall run must actually receive and smooth the injected prediction error") }
	when WALLRUN_OCCLUDED_CORRECTION {
		assert(demo_owner_clipped_frames>0 && demo_owner_released_frames>0,"actual occluded correction must constrain and release the rendered camera")
		fmt.printf("[Occluded owner render] constrained=%d released=%d max_constraint=%.6f\n",demo_owner_clipped_frames,demo_owner_released_frames,demo_owner_max_eye_constraint)
	}
	fmt.printf("[Movement peers] seen=%v crouched=%v sliding=%v pose_smoothed=%v unsafe_pose=%d\n",demo_peer_seen,demo_peer_crouched,demo_peer_sliding,demo_peer_pose_smoothed,demo_peer_unsafe_pose)
	when WALLRUN_REMOTE_GAPS {
		fmt.printf("[Movement gaps] dropped=%d capped_ticks=%d\n",demo_peer_dropped,demo_peer_extrap_ticks)
		assert(demo_peer_dropped>0 && demo_peer_extrap_ticks>0,"remote gap smoke must reach the extrapolation horizon")
	}
	when WALLRUN_STALE_OWNER {
		assert(demo_stale_injected,"live smoke must inject an owner snapshot older than prediction history")
		fmt.printf("[Movement stale] age=%d ignored=true movement_unchanged=true clock_unchanged=true\n",demo_stale_age)
	}
}

// Replay one genuinely received attached-owner packet after its inputs have
// expired. The normal packet has already been applied by the real receive path.
wallrun_demo_stale_owner :: proc(world: ^Client_World,snapshot: ^Server_Snapshot_Packet) {
	if !demo_stale_captured && snapshot.local_wallrun.active {
		demo_stale_snapshot=snapshot^; demo_stale_captured=true
	}
	if !demo_stale_captured || demo_stale_injected || snapshot.tick_id<=demo_stale_snapshot.tick_id+PREDICTION_BUFFER_SIZE+60 { return }
	before:=world.prediction.predicted_char
	before_clock:=client_world_render_tick(world)
	before_ack:=world.prediction.last_ack_tick
	client_world_apply_snapshot(world,&demo_stale_snapshot)
	assert(world.prediction.predicted_char==before && world.prediction.last_ack_tick==before_ack,"stale owner packet must not rewind live movement")
	assert(client_world_render_tick(world)==before_clock,"stale owner packet must not rewind the live render clock")
	demo_stale_age=snapshot.tick_id-demo_stale_snapshot.tick_id; demo_stale_injected=true
}

// Test-only loss of remote entity records for 20 ticks every two seconds.
// Owner reconciliation and other snapshot data still traverse the real path.
wallrun_demo_filter_peers :: proc(snap: ^Server_Snapshot_Packet, owner: Entity_ID) {
	phase:=snap.tick_id%120
	if phase<40 || phase>=60 { return }
	count:=0
	for i in 0..<int(snap.entity_count) {
		if snap.entities[i].id!=owner { demo_peer_dropped+=1; continue }
		snap.entities[count]=snap.entities[i]; count+=1
	}
	snap.entity_count=u8(count)
}
