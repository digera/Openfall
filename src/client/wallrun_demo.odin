package main

import "core:fmt"
import "core:os"

// Explicit build-only smoke harness. It uses the real network handshake,
// shared movement, prediction, rendering, HUD and camera; no teleports or
// physics overrides. Never enabled in a normal playable build.
WALLRUN_AUTOPLAY :: #config(WALLRUN_AUTOPLAY, false)
#assert(!WALLRUN_AUTOPLAY || WALLRUN_COURSE)
demo_ticks: int
demo_wall_ticks: int
demo_entries: int
demo_previous: bool
demo_chains: int
demo_wall_jumps: int
demo_landed_since_entry: bool
demo_last_normal: vec3
demo_slide_ticks: int

wallrun_demo_input :: proc(gc: ^Game_Client) -> Input_State {
	demo_ticks += 1
	c := gc.client_world.prediction.predicted_char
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
		client_cleanup()
		os.exit(demo_wall_ticks > 10 && demo_chains > 0 && demo_wall_jumps > 0 && demo_slide_ticks>0 ? 0 : 1)
	}
	yaw: f32 = -0.12
	if demo_entries > 0 && !c.on_ground { yaw = demo_last_normal.y > 0 ? 0.6 : -0.6 }
	if c.wallrun.active { yaw = 0 }
	jump := demo_ticks == 30 || (c.wallrun.active && c.wallrun.ticks >= 18)
	if jump && c.wallrun.active { demo_wall_jumps += 1 }
	gc.view_yaw = yaw
	gc.view_pitch = 0
	return {move_fwd=1, sprint=true, yaw=yaw, jump=jump,crouch=demo_ticks>=20 && demo_ticks<=30}
}
