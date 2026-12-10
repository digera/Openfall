package main

import "core:math"

// Autoplay fixture only: choose a quantized wish accepted at tick start but
// pointing away at the next curved substep. The supplied character is copied;
// ordinary gameplay never calls this or changes input on the player's behalf.
wallrun_ore_input_candidate :: proc(c: Character_State) -> (input: Input_State, normal, velocity: vec3, found: bool) {
	if !c.wallrun.active || int(c.wallrun.surface)<=NUM_SOLID_BOXES { return }
	input={move_fwd=1,sprint=true,yaw=math.atan2(c.vel.y,c.vel.x)}
	prepared:=c; wallrun_tick(&prepared,input_quantize(input),false,SIMULATION_DT)
	if !prepared.wallrun.active { return }
	velocity=clamp_horizontal(prepared.vel,CHARACTER_MAX_SPEED)
	sweeps:=max(int(math.ceil(wallrun_speed(velocity)*SIMULATION_DT/WALLRUN.curve_step)),1)
	if sweeps<2 { return }
	old:=prepared.wallrun.normal
	n,surface,contact:=wallrun_probe(c.pos+velocity*(SIMULATION_DT/f32(sweeps)),-old,WALLRUN.probe)
	if !contact || surface!=prepared.wallrun.surface || dot_vec3(old,n)<WALLRUN.normal_match || len2_vec3(n-old)<1e-8 { return }
	middle:=norm_vec3(old+n); turn:=norm_vec3(n-old)
	wish:=middle*WALLRUN.leave_input+turn*math.sqrt(1-WALLRUN.leave_input*WALLRUN.leave_input)
	input.yaw=math.atan2(wish.y,wish.x); input=input_quantize(input); wish=wallrun_wish(input)
	heading:=norm_vec3(velocity-old*dot_vec3(velocity,old))
	if dot_vec3(wish,old)>=WALLRUN.leave_input || dot_vec3(wish,n)<=WALLRUN.leave_input || dot_vec3(wish,heading)<WALLRUN.reverse_dot { return }
	normal=n; found=true
	return
}
