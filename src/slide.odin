package main

import "core:math"

Slide_State :: struct {
	active, crouched, held, was_grounded: bool,
	ticks, cooldown: u8,
}

character_height :: proc(c: Character_State) -> f32 { return c.slide.crouched ? SLIDE.height : CHARACTER_HEIGHT_M }
character_eye_height :: proc(c: Character_State) -> f32 { return c.slide.crouched ? SLIDE.eye_height : CHARACTER_EYE_HEIGHT_M }

// Gameplay eye excludes view bob and interpolation but shares geometric
// clearance with the camera, including tight overhead contacts.
character_eye_position :: proc(c: Character_State) -> vec3 {
	return camera_safe_eye(c,c.pos+vec3{0,0,character_eye_height(c)})
}

slide_tick :: proc(c: ^Character_State, input: Input_State) {
	s:=&c.slide
	if c.dead { s^={}; return }
	pressed:=input.crouch && !s.held
	landed:=c.on_ground && !s.was_grounded
	s.held=input.crouch
	s.was_grounded=c.on_ground
	if s.cooldown>0 { s.cooldown-=1 }
	if s.active && (!input.crouch || !c.on_ground || s.ticks>=SLIDE.max_ticks || wallrun_speed(c.vel)<SLIDE.end_speed) {
		s.active=false
		c.hop.ground_ticks=0 // the existing landing grace also protects a slide exit
	}
	if input.crouch && c.on_ground { s.crouched=true }
	if !s.active && input.crouch && c.on_ground && (pressed || landed) &&
	   s.cooldown==0 && wallrun_speed(c.vel)>=SLIDE.min_speed {
		s.active=true; s.ticks=0; s.cooldown=SLIDE.cooldown_ticks
		v:=norm_vec3(vec3{c.vel.x,c.vel.y,0})*min(wallrun_speed(c.vel)+SLIDE.entry_boost,CHARACTER_MAX_SPEED)
		c.vel.x=v.x; c.vel.y=v.y
	}
	if s.active { s.ticks+=1 }
	slide_stance(c,input)
}

slide_stance :: proc(c: ^Character_State, input: Input_State) {
	if !c.on_ground { c.slide.active=false }
	if (!input.crouch || !c.on_ground) && !simulate_character_blocked(c.pos) {
		c.slide.crouched=false
	}
}

slide_velocity :: proc(c: ^Character_State, input: Input_State, dt: f32) -> vec3 {
	v:=vec3{c.vel.x,c.vel.y,0}
	pace:=wallrun_speed(v)
	if pace<0.001 { return v }
	heading:=v/pace
	wish:=wallrun_wish(input)
	braking:=dot_vec3(heading,wish)<WALLRUN.reverse_dot
	// A slide jump takes this tick's full momentum before ground friction.
	if c.slide.ticks>1 && c.hop.buffer_ticks==0 {
		pace=max(pace-(SLIDE.drag+(braking ? SLIDE.brake : 0))*dt,0)
	}
	if len2_vec3(wish)>0.5 && !braking {
		heading=norm_vec3(heading+(wish-heading)*(1-math.exp(-SLIDE.steer_rate*dt)))
	}
	return heading*pace
}

slide_camera_step :: proc(current: f32, crouched: bool, dt: f32) -> f32 {
	return current+((crouched ? 1.0 : 0.0)-current)*(1-math.exp(-max(dt,0)*SLIDE.camera_rate))
}
