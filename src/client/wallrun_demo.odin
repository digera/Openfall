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

wallrun_demo_input :: proc(gc: ^Game_Client) -> Input_State {
	demo_ticks += 1
	c := gc.client_world.prediction.predicted_char
	if c.wallrun.active {
		demo_wall_ticks += 1
		if !demo_previous {
			demo_entries += 1
			fmt.printf("[Wallrun demo] entry %d: speed %.2f normal %.2f %.2f\n", demo_entries, wallrun_speed(c.vel), c.wallrun.normal.x, c.wallrun.normal.y)
		}
	}
	demo_previous = c.wallrun.active
	if demo_ticks >= 600 {
		fmt.printf("[Wallrun demo] ticks=%d wall_ticks=%d entries=%d\n", demo_ticks, demo_wall_ticks, demo_entries)
		client_cleanup()
		os.exit(demo_wall_ticks > 10 ? 0 : 1)
	}
	yaw: f32 = -0.12
	if demo_ticks > 90 { yaw = 0.25 }
	gc.view_yaw = yaw
	gc.view_pitch = 0
	return {move_fwd=1, sprint=true, yaw=yaw, jump=demo_ticks==30 || demo_ticks==90 || demo_ticks==180}
}
