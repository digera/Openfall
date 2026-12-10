package main

import "core:math"
import "core:fmt"
import "core:os"

WALLRUN_CYCLE_BUFFER :: #config(WALLRUN_CYCLE_BUFFER,false)
#assert(!WALLRUN_CYCLE_BUFFER || (WALLRUN_SLIDE_CYCLE_COURSE && WALLRUN_AUTOPLAY))

demo_cycle_phase,demo_cycle_entries,demo_cycle_wall_jumps,demo_cycle_landings:int
demo_cycle_slides,demo_cycle_slide_jumps,demo_cycle_buffered,demo_cycle_held_ground:int
demo_cycle_wall_ticks,demo_cycle_slide_ticks:int
demo_cycle_finished:bool

wallrun_demo_slide_cycle :: proc(gc:^Game_Client,c:Character_State) -> Input_State {
	if demo_ticks==1 { fmt.printf("[Cycle start] initialized=%v pos=%v\n",gc.client_world.prediction.initialized,c.pos) }
	assert(!simulate_character_blocked(c.pos,character_height(c)),"live wall-slide cycle body must remain clear")
	if demo_ticks>=1200 {
		fmt.printf("[Cycle demo] ticks=1200 buffered=%v entries=%d wall_jumps=%d landings=%d slides=%d slide_jumps=%d landing_hops=%d wall_ticks=%d slide_ticks=%d finished=%v\n",WALLRUN_CYCLE_BUFFER,demo_cycle_entries,demo_cycle_wall_jumps,demo_cycle_landings,demo_cycle_slides,demo_cycle_slide_jumps,demo_cycle_buffered,demo_cycle_wall_ticks,demo_cycle_slide_ticks,demo_cycle_finished)
		assert(demo_cycle_finished && demo_cycle_entries==4 && demo_cycle_wall_jumps==4 && demo_cycle_landings==4 && demo_cycle_slides==4 && demo_cycle_slide_jumps==3 && demo_cycle_buffered==(WALLRUN_CYCLE_BUFFER ? 4 : 0),"live route must finish exactly four wall-slide loops without extra hops or entries")
		wallrun_demo_report_peers(); client_cleanup(); os.exit(0)
	}
	if demo_cycle_finished { return {crouch=true,yaw=0} }
	b:=&world_solid_boxes[0]; n:=box_unrot(b,{0,1,0}); tangent:=box_unrot(b,{1,0,0})
	wish:=tangent; input:=Input_State{move_fwd=1,sprint=true,crouch=demo_cycle_phase!=0}
	switch demo_cycle_phase {
	case 0:
		if !c.wallrun.active { wish=tangent-n*0.7 }
		if demo_ticks==30 && demo_cycle_entries==0 { input.jump=true }
		if c.wallrun.active && c.wallrun.ticks>=3 && !c.hop.jump_held { input.jump=true; input.crouch=true; demo_cycle_phase=1; demo_cycle_wall_jumps+=1 }
	case 1:
		if c.on_ground { demo_cycle_phase=2; demo_cycle_landings+=1 }
		else { when WALLRUN_CYCLE_BUFFER {
			if !c.hop.jump_held {
				forecast:=c; next:=Input_State{move_fwd=1,crouch=true,yaw=math.atan2(tangent.y,tangent.x)}
				for _ in 0..<int(HOP_GRACE_TICKS) {
					simulate_character_step(&forecast,input_quantize(next),SIMULATION_DT)
					if forecast.on_ground { input.jump=true; demo_cycle_phase=4; break }
				}
			}
		} }
	case 2:
		wish=tangent-n*0.7; input.jump=demo_cycle_held_ground>0
		if demo_cycle_held_ground>0 { demo_cycle_held_ground-=1 }
		launch_distance:=CHARACTER_RADIUS_M*1.7+WALLRUN.probe+wallrun_speed(c.vel)*SIMULATION_DT*0.6
		face:=b.center+n*b.half.y
		if c.slide.active && c.slide.ticks>=3 && !c.hop.jump_held && demo_cycle_held_ground==0 && dot_vec3(c.pos-face,n)<launch_distance { input.jump=true; demo_cycle_phase=3; demo_cycle_slide_jumps+=1 }
	case 3:
		wish=tangent-n*0.7
		if c.wallrun.active { demo_cycle_phase=0 }
	case 4:
		input.jump=true
		if c.landing.fall_speed>0 && !c.on_ground && c.vel.z>0 { demo_cycle_buffered+=1; demo_cycle_phase=5 }
	case 5:
		input.jump=true
		if c.on_ground { demo_cycle_phase=2; demo_cycle_landings+=1; demo_cycle_held_ground=3 }
	}
	input.yaw=math.atan2(wish.y,wish.x); gc.view_yaw=input.yaw; gc.view_pitch=0
	return input
}

wallrun_demo_cycle_observe :: proc(before,c:Character_State,input:Input_State) {
	if demo_cycle_finished { return }
	pace:=wallrun_speed(before.vel); after:=wallrun_speed(c.vel)
	if c.wallrun.active { demo_cycle_wall_ticks+=1 }
	if c.slide.active { demo_cycle_slide_ticks+=1 }
	if c.wallrun.active && !before.wallrun.active {
		demo_cycle_entries+=1
		assert(abs(after-min(pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED))<0.002,"live wall entry must preserve exactly its capped boost")
	}
	if c.slide.active && !before.slide.active {
		demo_cycle_slides+=1
		assert(abs(after-min(pace+SLIDE.entry_boost,CHARACTER_MAX_SPEED))<0.002,"live landing slide must preserve exactly its capped boost")
		fmt.printf("[Cycle landing] cycle=%d speed=%.3f buffered_hops=%d\n",demo_cycle_slides,after,demo_cycle_buffered)
	}
	if before.wallrun.active && input.jump { assert(abs(after-min(pace+WALLRUN.jump_boost,CHARACTER_MAX_SPEED))<0.002,"live wall jump must preserve its capped boost") }
	if before.slide.active && input.jump && !before.hop.jump_held { assert(abs(after-pace)<0.001,"live slide jump must retain momentum") }
	if before.slide.active && c.slide.active && c.hop.buffer_ticks==0 { assert(abs(after-(pace-SLIDE.drag*SIMULATION_DT))<0.002,"live sustained slide must apply only its specified drag") }
	if c.landing.fall_speed>0 && !c.on_ground { assert(!c.slide.active && abs(after-pace)<0.001,"live buffered landing hop must retain momentum without a slide boost") }
	if demo_cycle_wall_jumps==4 && demo_cycle_landings==4 && c.slide.active {
		demo_cycle_finished=true
		fmt.printf("[Cycle complete] tick=%d speed=%.3f buffered=%v\n",demo_ticks,after,WALLRUN_CYCLE_BUFFER)
	}
}
