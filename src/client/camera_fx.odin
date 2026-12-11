package main

// Camera feel: head bob, landing dip, cast kicks, strafe lean and the flashes
// driven by what the prediction reports. Renderer-independent; the scene
// builder reads it when it places the eye.

import "core:math"

Camera_FX :: struct {
	bob_phase:   f32,
	bob_amount:  f32,
	land_dip:    f32,
	land_vel:    f32,
	hurt:        f32,
	mend:        f32,
	flash:       f32,
	fov_kick:    f32,
	cast_kick:   f32,
	roll:        f32,
	wall_roll:   f32,
	crouch_blend: f32,
	sprint_blend: f32,
	prev_on_ground: bool,
	prev_vel_z:  f32,
}

camera_fx_init :: proc(fx: ^Camera_FX) {
	fx^ = {}
	fx.prev_on_ground = true
}

camera_fx_on_cast :: proc(fx: ^Camera_FX, spell: Spell_ID) {
	#partial switch spell {
	case .Arcane_Missile: fx.cast_kick += 0.010
	case .Arcane_Orb:     fx.cast_kick += 0.028; fx.fov_kick = max(fx.fov_kick, 0.35)
	case .Frost_Lance:    fx.cast_kick += 0.020
	case .Call_Lightning: fx.cast_kick += 0.030; fx.fov_kick = max(fx.fov_kick, 0.40)
	case .Blink:          // handled when the teleport lands
	case .Friendly_Heal:  fx.cast_kick += 0.012
	}
}

camera_fx_update :: proc(fx: ^Camera_FX, gc: ^Game_Client, dt: f32) {
	pred := &gc.client_world.prediction
	char := pred.predicted_char
	fx.crouch_blend=slide_camera_step(fx.crouch_blend,char.slide.crouched,dt)

	// Head bob scales with horizontal speed, only on the ground
	speed := math.sqrt(char.vel.x * char.vel.x + char.vel.y * char.vel.y)
	target_bob: f32 = 0
	if char.on_ground && !char.dead && pred.initialized {
		target_bob = clampf(speed / CHARACTER_WALK_SPEED, 0, 1.3)
	}
	if char.slide.crouched { target_bob = 0 }
	fx.bob_amount += (target_bob - fx.bob_amount) * min(dt * 9.0, 1.0)
	fx.bob_phase += dt * (6.8 + speed * 0.45) * (char.on_ground ? 1.0 : 0.25)

	// Landing dip: a damped spring kicked by the impact velocity
	if !fx.prev_on_ground && char.on_ground && fx.prev_vel_z < -MOVEMENT_CAMERA.landing_min_speed {
		fx.land_vel -= clampf(-fx.prev_vel_z * MOVEMENT_CAMERA.landing_scale, MOVEMENT_CAMERA.landing_min_kick, MOVEMENT_CAMERA.landing_max_kick)
	}
	fx.prev_on_ground = char.on_ground
	fx.prev_vel_z = char.vel.z
	fx.land_dip,fx.land_vel=camera_landing_step(fx.land_dip,fx.land_vel,dt)

	// Events from reconciliation
	if pred.damage_taken > 0 {
		fx.hurt = min(fx.hurt + pred.damage_taken / 45.0, 1.0)
		pred.damage_taken = 0
	}
	// Health arriving is the only confirmation a heal landed, so the mend
	// bloom is driven off the snapshot rather than off the release.
	if pred.healed > 0 {
		fx.mend = min(fx.mend + pred.healed / 45.0, 1.0)
		pred.healed = 0
	}
	if pred.teleported {
		fx.flash = 1.0
		fx.fov_kick = 1.0
		pred.teleported = false
	}
	if pred.launched {
		fx.fov_kick = max(fx.fov_kick, 0.6)
		pred.launched = false
	}
	if pred.respawned {
		fx.flash = 0.7
		pred.respawned = false
	}

	fx.hurt *= math.exp(-dt * 2.6)
	fx.mend *= math.exp(-dt * 2.2)
	fx.flash *= math.exp(-dt * 5.5)
	fx.fov_kick *= math.exp(-dt * 6.5)
	fx.cast_kick *= math.exp(-dt * 11.0)

	// A lit beam shivers the view a little for as long as it is held.
	if _, lit := client_world_local_beam(&gc.client_world); lit {
		t := f32(gc.client_world.local_time)
		fx.cast_kick = max(fx.cast_kick, 0.0025 + 0.0025 * math.sin(t * 41.0) * math.sin(t * 13.0))
	}

	// Lean into strafes
	old_strafe,old_wall:=fx.roll,fx.wall_roll
	fx.wall_roll = wallrun_roll_step(fx.wall_roll, char.wallrun, gc.view_yaw, dt)
	fx.roll=camera_strafe_roll_step(fx.roll,char.vel,char.wallrun.active,gc.view_yaw,dt)
	when WALLRUN_AUTOPLAY {
		strafe_target:=char.wallrun.active ? 0 : -dot_vec3(char.vel,camera_right(gc.view_yaw))*MOVEMENT_CAMERA.strafe_roll_per_speed
		wall_target:=wallrun_roll_target(char.wallrun,gc.view_yaw)
		assert(fx.roll>=min(old_strafe,strafe_target)-1e-6 && fx.roll<=max(old_strafe,strafe_target)+1e-6 && fx.wall_roll>=min(old_wall,wall_target)-1e-6 && fx.wall_roll<=max(old_wall,wall_target)+1e-6,"live camera bank must ease within each component's previous value and target")
	}

	sprinting := gc.move_input.sprint && speed > CHARACTER_WALK_SPEED * 1.1 && char.on_ground
	fx.sprint_blend += ((sprinting ? 1.0 : 0.0) - fx.sprint_blend) * min(dt * 6.0, 1.0)
}
