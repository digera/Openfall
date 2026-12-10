package main

import "core:fmt"

WALLRUN_OWNER_CORRECTION :: #config(WALLRUN_OWNER_CORRECTION,false)
#assert(!WALLRUN_OWNER_CORRECTION || (WALLRUN_AUTOPLAY && WALLRUN_GEOMETRY_DEMO==0 && !WALLRUN_TUNNEL_DEMO && !WALLRUN_STALE_OWNER))
demo_owner_error_injected,demo_owner_error_corrected: bool

// Explicit live fault fixture. Only local prediction is displaced; unchanged
// server simulation and real received snapshots must recover it normally.
wallrun_demo_inject_owner_error :: proc(gc: ^Game_Client) {
	pred:=&gc.client_world.prediction
	c:=&pred.predicted_char
	if demo_owner_error_injected || !c.wallrun.active || c.wallrun.surface!=1 || c.wallrun.ticks<5 || c.wallrun.ticks>=12 || len_vec3(pred.smooth_offset)>0.0001 { return }
	displacement:=norm_vec3(vec3{c.vel.x,c.vel.y,0})*1.2
	assert(!simulate_character_blocked(c.pos+displacement),"live correction fixture must keep the displaced body clear")
	c.pos+=displacement; pred.prev_char.pos+=displacement
	demo_owner_error_injected=true
	fmt.printf("[Owner correction] injected=%.3f m wall_tick=%d\n",len_vec3(displacement),c.wallrun.ticks)
}

wallrun_demo_apply_owner_snapshot :: proc(gc: ^Game_Client,snapshot: ^Server_Snapshot_Packet) {
	pred:=&gc.client_world.prediction
	before:=pred.predicted_char; before_count:=pred.mispredict_count; before_fx:=gc.fx
	alphas:=[3]f32{0,0.5,1}; old_render:[3]vec3
	for alpha,index in alphas { old_render[index]=client_prediction_render_pos(pred,alpha) }
	client_world_apply_snapshot(&gc.client_world,snapshot)
	if !demo_owner_error_injected || demo_owner_error_corrected || pred.mispredict_count==before_count { return }
	distance:=len_vec3(before.pos-pred.predicted_char.pos)
	assert(distance>1 && distance<MOVEMENT_CAMERA.correction_limit && !pred.teleported,"live fixture must receive an ordinary correction larger than the old one-metre cap")
	assert(pred.predicted_char.wallrun.active && pred.predicted_char.wallrun==before.wallrun && len_vec3(pred.predicted_char.vel-before.vel)<0.01,"real authority must restore the position without changing the valid wall run or momentum")
	max_jump:f32
	for alpha,index in alphas { max_jump=max(max_jump,len_vec3(client_prediction_render_pos(pred,alpha)-old_render[index])) }
	assert(max_jump<0.00001 && gc.fx==before_fx,"live reconciliation must preserve interpolated position and camera easing history")
	demo_owner_error_corrected=true
	fmt.printf("[Owner correction] distance=%.3f render_jump=%.6f momentum=true wall_state=true camera_history=true\n",distance,max_jump)
}
