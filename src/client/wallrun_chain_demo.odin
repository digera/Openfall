package main

import "core:math"
import "core:fmt"
import "core:os"

demo_ore_chain_pending: bool
demo_ore_chain_locked_transfers: int
demo_ore_chain_normal: vec3
demo_ore_chain_jump_pace,demo_ore_chain_previous_pace,demo_ore_chain_entry_pace: f32
demo_ore_chain_air_ticks: int

// Explicit course autoplay: sustained real airborne jumps across physical
// gaps, attaching to each new core while its predecessor is still locked.
wallrun_demo_ore_chain :: proc(gc: ^Game_Client,c: Character_State) -> Input_State {
	if gc.client_world.prediction.initialized {
		assert(!simulate_character_blocked(c.pos,character_height(c)),"live core chain hull must stay clear")
		if demo_entries>0 && demo_wall_jumps<len(WALLRUN_ORE_CHAIN_BASES) { assert(!c.on_ground,"live core chain cannot touch the ground between jumps") }
	}
	if demo_ore_chain_pending {
		assert(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.hop.buffer_ticks==0 && c.vel.z>0,"live core jump must launch once")
		assert(dot_vec3(c.wallrun.locked_normal,demo_ore_chain_normal)>0.9999 && dot_vec3(c.vel,demo_ore_chain_normal)>wallrun_speed(c.vel)*0.5,"live core jump must use the present face")
		assert(c.wallrun.locked_surfaces==(u32(1)<<uint(NUM_SOLID_BOXES+demo_entries-1)),"live core jump must lock the departed tower identity")
		assert(wallrun_speed(c.vel)>=min(demo_ore_chain_jump_pace+WALLRUN.jump_boost,CHARACTER_MAX_SPEED)-0.01,"live core jump must keep and boost momentum")
		demo_wall_jumps+=1; demo_ore_chain_pending=false
		fmt.printf("[Ore chain] jump=%d speed=%.3f current_face=true\n",demo_wall_jumps,wallrun_speed(c.vel))
		if demo_wall_jumps==len(WALLRUN_ORE_CHAIN_BASES) { demo_geometry_exit=true }
	}
	if c.wallrun.active {
		demo_wall_ticks+=1
		if !demo_previous {
			demo_entries+=1
			assert(demo_entries<=len(WALLRUN_ORE_CHAIN_BASES) && c.wallrun.surface==u8(NUM_SOLID_BOXES+demo_entries),"live chain must visit each core in order")
			assert(wallrun_speed(c.vel)>=min(demo_ore_chain_previous_pace+WALLRUN.entry_boost,CHARACTER_MAX_SPEED)-0.01,"live chained entry must carry incoming momentum")
			demo_ore_chain_entry_pace=wallrun_speed(c.vel)
			if demo_entries>1 {
				assert(c.wallrun.lock_ticks>0 && c.wallrun.locked_surfaces==(u32(1)<<uint(NUM_SOLID_BOXES+demo_entries-2)),"each new core must attach while its predecessor is still locked")
				demo_ore_chain_locked_transfers+=1
			}
			fmt.printf("[Ore chain] entry=%d speed=%.3f lock_ticks=%d\n",demo_entries,wallrun_speed(c.vel),c.wallrun.lock_ticks)
		}
		assert(abs(wallrun_speed(c.vel)-demo_ore_chain_entry_pace)<0.01,"live curved chain cannot bleed momentum while attached")
	} else if demo_wall_jumps>0 && demo_wall_jumps<len(WALLRUN_ORE_CHAIN_BASES) { demo_ore_chain_air_ticks+=1 }
	demo_previous=c.wallrun.active
	if demo_ticks>=600 {
		assert(demo_entries==len(WALLRUN_ORE_CHAIN_BASES) && demo_wall_jumps==demo_entries && demo_ore_chain_air_ticks>0 && demo_ore_chain_locked_transfers==demo_entries-1 && demo_geometry_exit,"live chain must cross every gap and complete every jump")
		fmt.printf("[Ore chain] entries=%d jumps=%d air_ticks=%d transfers_during_lock=%d\n",demo_entries,demo_wall_jumps,demo_ore_chain_air_ticks,demo_ore_chain_locked_transfers)
		fmt.printf("[Geometry demo] ticks=600 route=6 wall_ticks=%d entries=%d exit=%v\n",demo_wall_ticks,demo_entries,demo_geometry_exit)
		wallrun_demo_report_peers(); client_cleanup(); os.exit(0)
	}
	yaw:=(c.wallrun.active || demo_wall_jumps>0) ? math.atan2(c.vel.y,c.vel.x) : math.PI/2+0.1
	input:=Input_State{move_fwd=demo_geometry_exit ? 0 : 1,sprint=true,yaw=yaw,jump=c.wallrun.active && c.wallrun.ticks>=3}
	if input.jump {
		n,_,found:=wallrun_probe(c.pos,-c.wallrun.normal,WALLRUN.probe)
		assert(found && dot_vec3(n,c.wallrun.normal)>=WALLRUN.normal_match,"live jump must have a compatible current face")
		demo_ore_chain_normal=n; demo_ore_chain_jump_pace=wallrun_speed(c.vel); demo_ore_chain_pending=true
	}
	demo_ore_chain_previous_pace=wallrun_speed(c.vel)
	gc.view_yaw=yaw; gc.view_pitch=0
	return input
}
