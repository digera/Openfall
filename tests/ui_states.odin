package main

// The situations the interface has to lay out, set up by hand on a client that
// has never seen a server: ui_tests.odin checks each one at many window sizes.
// They lean towards the worst case: longest names, largest numbers, everything
// on screen at once.

Ui_State :: enum {
	Searching,
	Pick_Team,
	Name_Entry,
	Rejected,
	Joining,
	Warmup,
	Fight,
	Beam,
	Kill,
	Centre_Race,
	Centre_Unclaimed,
	Dead,
	Round_Over,
	Scoreboard,
	Scoreboard_Dead,
	Scoreboard_Over,
	Menu,
	Spectating,
}

ui_state_name :: proc(text: string) -> (name: Player_Name) {
	for c in transmute([]u8)text {
		if name.len < MAX_PLAYER_NAME_LEN {
			name.text[name.len] = c
			name.len += 1
		}
	}
	return
}

ui_state_set :: proc(gc: ^Game_Client, state: Ui_State) {
	world := &gc.client_world
	client_world_init(world)
	gc.reject_timer = 0
	gc.is_spectating = false
	gc.name_editing = false
	gc.charging_spell = .None
	gc.cooldowns = {}
	gc.selected_slot = 0
	gc.player_name = ui_state_name("Wmwmwmwmwmwmwmwm")
	gc.have_lobby = true
	gc.lobby = {humans = {5, 4, 4}, bots = {12, 12, 12}, team_size = 6}
	gc.frame_stats = {last_fps = 1440, frame_ms = 188.8, gpu_ms = 18.88}
	input.key_tab = false
	world.local_time = 100.2
	world.client_tick = 8888888

	switch state {
	case .Searching:
		gc.phase = .Connecting
		return
	case .Pick_Team:
		gc.phase = .Team_Select
		return
	case .Name_Entry:
		gc.phase = .Team_Select
		gc.name_editing = true
		return
	case .Rejected:
		gc.phase = .Team_Select
		gc.reject_timer = 1
		gc.reject_reason = .Team_Most_Populated
		return
	case .Joining:
		gc.phase = .Joining
		gc.chosen_team = .Gamma
		return
	case .Warmup, .Fight, .Beam, .Kill, .Centre_Race, .Centre_Unclaimed, .Dead, .Round_Over, .Scoreboard, .Scoreboard_Dead, .Scoreboard_Over, .Menu, .Spectating:
	}

	gc.phase = .Playing
	world.local_team = .Beta
	world.local_entity_id = 1
	world.have_game_state = true
	gs := &world.game_state
	gs.match_state = u8(Match_State.Active)
	gs.match_time = 5999
	gs.essence = {88888, 88888, 88888}
	gs.wallets[1] = {8888, 8888, 8888, 8888}

	pred := &world.prediction
	pred.initialized = true
	me := &pred.predicted_char
	me^ = {}
	me.health, me.mana, me.stamina = 288, 188, 88
	hud_state.health_trail = HEALTH_MAX
	me.carrying_ore[1] = CARRY_CAPACITY_MAX
	me.slow_ticks = 60
	// Beside the crusher, so there is something to say about the rocks.
	me.pos = crusher_position(.Beta)

	for i in 1 ..= 34 {
		slot := &world.roster[i]
		slot.present = true
		slot.is_bot = i > 16
		slot.team = team_from_index(i % TEAM_COUNT)
		slot.name = ui_state_name(i % 4 == 0 ? "Wmwmwmwmwmwmwmwm" : "Zog the Unmade")
		slot.stats = {kills = 188, deaths = 188, damage_dealt = 88888, damage_taken = 88888}
	}
	target := &world.remote_entities[4]
	target.id = 4
	target.active = true
	target.team = .Alpha
	target.display_state.health = 155
	target.carrying_ore[0] = 55
	world.target_id = 4

	for i in 0 ..< MAX_COMBAT_LOG_LINES {
		world.combat_log[i] = {
			live = true, seq = u8(i + 1), other_id = 4, spell_id = .Thunderbolt, damage = 888,
			event_type = Combat_Event_Type(i % 4), age = f32(5 - i) * 0.6,
		}
	}
	for spell in Spell_ID {
		gc.cooldowns[spell] = SPELL_DEFS[spell].cooldown_sec * 0.6
	}
	gc.cooldowns[.Arcane_Missile] = 0
	gc.cooldowns[.Thunderbolt] = 0
	gc.cooldowns[.Friendly_Heal] = 0
	gc.charging_spell = .Arcane_Missile
	gc.charge_accum = SPELL_DEFS[.Arcane_Missile].cast_time * 0.7
	world.hit_marker = 0.9

	switch state {
	case .Warmup:
		gs.match_state = u8(Match_State.Waiting)
		gs.match_time = 2
		gc.charging_spell = .None
	case .Beam:
		gc.selected_slot = 4
		gc.charging_spell = .Thunderbolt
		me.mana = 9
	case .Kill:
		world.kill_marker = 0.8
		me.mana = 5
		gc.charging_spell = .None
		gc.cooldowns = {}
		me.carrying_ore = {}
	case .Centre_Race:
		gs.centre_open = true
		centre := &world.towers.towers[0]
		centre.owner = .Gamma
		centre.live_count = centre.max_count - 1
	case .Centre_Unclaimed:
		gs.centre_open = true
		centre := &world.towers.towers[0]
		centre.owner = .None
		centre.live_count = 0
		for i in 0 ..< centre.max_count {
			centre.nodes[i].alive = false
		}
	case .Dead:
		me.dead = true
		me.health = 0
		me.respawn_timer = 5
		gc.charging_spell = .None
		world.target_id = INVALID_ENTITY
	case .Round_Over:
		gs.match_state = u8(Match_State.Ended)
		gs.match_result = u8(Match_Result.Team_Wins)
		gs.winner = u8(Team_ID.Gamma)
	case .Scoreboard:
		input.key_tab = true
	case .Scoreboard_Dead:
		input.key_tab = true
		me.dead = true
		me.respawn_timer = 5
	case .Scoreboard_Over:
		input.key_tab = true
		gs.match_state = u8(Match_State.Ended)
		gs.match_result = u8(Match_Result.Team_Wins)
		gs.winner = u8(Team_ID.Gamma)
	case .Menu:
		gc.phase = .In_Menu
		gc.reject_timer = 1
		gc.reject_reason = .Address_Full
	case .Spectating:
		gc.is_spectating = true
		world.local_team = .Spectator
	case .Fight, .Searching, .Pick_Team, .Name_Entry, .Rejected, .Joining:
	}
}
