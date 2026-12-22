package main

// The pickaxe as this client sees it: a stroke clock per body, run on the same
// pick_step the server mines with.
//
// Your own swing is predicted. The client has the same towers, your view and
// what you are casting, so the pick comes out the frame the rock is in reach
// instead of a round trip later. The rock itself still comes off when the
// server's strike arrives; a swing the server refused (a body in the way)
// lands on nothing.
//
// Everyone else's swing comes from one snapshot bit. The clock starts on the
// edge, runs at the shared period and finishes its stroke when the bit drops,
// so a remote miner is a steady rhythm rather than a pose sent every tick.

Pick_View :: struct {
	arm:      Pick_State,
	size:     f32, // 0..1: how far the pick is out of the hand
	hit_dist: f32, // last rock distance, for the lunge
	slam_t:   f32, // seconds since the head last landed on rock, for the flash
}

Client_Picks :: struct {
	views: [MAX_ENTITIES]Pick_View,
}

PICK_SHOW_RATE :: f32(9) // per second, coming out of the hand
PICK_HIDE_RATE :: f32(5) // per second, going back

client_picks_tick :: proc(gc: ^Game_Client, dt: f32) {
	world := &gc.client_world
	pred := &world.prediction
	playing := (gc.phase == .Playing || gc.phase == .In_Menu) && pred.initialized && !gc.is_spectating
	ended := world.have_game_state && Match_State(world.game_state.match_state) == .Ended

	for i in 1 ..< MAX_ENTITIES {
		id := Entity_ID(i)
		v := &gc.picks.views[i]

		alive := false
		eye, dir: vec3
		team: Team_ID
		casting := false
		swinging := false // the server says this body is mid-swing (remotes only)
		local := id == world.local_entity_id
		if local {
			if playing && !ended && !pred.predicted_char.dead {
				alive = true
				eye = character_eye_position(pred.predicted_char)
				dir = camera_forward(gc.view_yaw, gc.view_pitch)
				team = world.local_team
				// A wind-up, a tapped spell on its way out, or the frame a cast
				// fired: the pick goes away and waits, as it does on the server.
				casting = gc.charging_spell != .None || gc.tap_spell != .None || gc.cast_pulse > 0.9 ||
					input.key_f || input.key_g
			}
		} else {
			r := &world.remote_entities[i]
			if r.active && r.count > 0 && !r.display_state.dead && !ended {
				alive = true
				eye = r.display_state.pos + vec3{0, 0, character_eye_height(r.display_state)}
				dir = camera_forward(r.display_state.yaw, r.display_state.pitch)
				team = r.team
				casting = r.channel_spell != .None || r.vacuuming
				swinging = r.mining
			}
		}
		if !alive || team == .None || team == .Spectator {
			v^ = {}
			continue
		}

		at, dist, _, _, aimed := pick_aim(&world.towers, eye, dir, team)
		if aimed {
			v.hit_dist = dist
		}
		ready := local ? aimed : swinging
		struck := pick_step(&v.arm, dt, ready, casting)

		if v.arm.active {
			v.size = min(v.size + dt * PICK_SHOW_RATE, 1)
		} else {
			v.size = max(v.size - dt * PICK_HIDE_RATE, 0)
		}
		v.slam_t += dt

		if struck && aimed {
			v.slam_t = 0
			if local {
				gc.fx.cast_kick += 0.006
			}
			client_audio_play_at(.Land, .Near, at, local ? 0.9 : 0.7)
		}
	}
}
