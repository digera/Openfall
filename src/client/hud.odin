package main

// The interface: lobby, menu, match header, vitals, hotbar, scoreboard and
// combat log. Positions are in units on the ui.w by ui.h canvas and everything
// is drawn through ui_draw.odin. The backend calls client_hud_draw between
// ui_begin and uploading ui.quads.

import "core:fmt"
import "core:math"

// ---- Palette ----------------------------------------------------------------

INK        :: Ui_Color{0.030, 0.032, 0.055, 0.72}   // behind everything in play
INK_SOLID  :: Ui_Color{0.040, 0.042, 0.070, 0.92}   // panels that are read, not glanced at
INK_LIFT   :: Ui_Color{0.105, 0.110, 0.165, 0.92}   // a row under the pointer
BONE       :: Ui_Color{0.94, 0.92, 0.86, 1}
ASH        :: Ui_Color{0.70, 0.69, 0.67, 1}
SMOKE      :: Ui_Color{0.50, 0.50, 0.53, 1}
HAIRLINE   :: Ui_Color{0.94, 0.92, 0.86, 0.14}
GOLD       :: Ui_Color{1.00, 0.82, 0.38, 1}
ALARM      :: Ui_Color{1.00, 0.46, 0.38, 1}
HEALTH_RED :: Ui_Color{0.93, 0.29, 0.26, 1}
MANA_BLUE  :: Ui_Color{0.33, 0.58, 1.00, 1}
STAM_GREEN :: Ui_Color{0.47, 0.83, 0.42, 1}
CHARGE     :: Ui_Color{0.45, 0.88, 1.00, 1}
FROST      :: Ui_Color{0.55, 0.92, 1.00, 1}

HUD_MARGIN :: f32(24)
CUT        :: f32(7)    // corners of panels and slots

SLOT       :: f32(68)
SLOT_GAP   :: f32(8)
KEY_SLOT   :: f32(54)
COMBAT_LOG_BOTTOM :: f32(130)   // from the last line to the bottom of the screen
COMBAT_LOG_ROW    :: f32(27)

BAR_SPLIT  :: f32(26)   // between the number row and the lettered keys
HOTBAR_W   :: HOTBAR_SLOTS * SLOT + (HOTBAR_SLOTS - 1) * SLOT_GAP + BAR_SPLIT + len(KEY_BINDS) * KEY_SLOT + (len(KEY_BINDS) - 1) * SLOT_GAP

// How long the pale end of the health bar takes to catch up with a hit.
HEALTH_TRAIL_PER_SEC :: f32(140)

Hud_State :: struct {
	time:         f64,   // local_time of the last frame drawn
	health_trail: f32,
}

hud_state: Hud_State

SPELL_ICONS := #partial [Spell_ID]Ui_Icon{
	.Arcane_Missile    = .Missile,
	.Arcane_Orb        = .Orb,
	.Frost_Lance       = .Lance,
	.Call_Lightning    = .Bolt,
	.Thunderbolt       = .Thunder,
	.Gust              = .Gust,
	.Stamina_To_Mana   = .Stamina_To_Mana,
	.Health_To_Stamina = .Health_To_Stamina,
	.Friendly_Heal     = .Health,
}

// Each spell's colour in the world, so a slot looks like what it throws.
SPELL_COLORS := #partial [Spell_ID]Ui_Color{
	.Arcane_Missile    = {0.80, 0.58, 1.00, 1},
	.Arcane_Orb        = {0.52, 0.60, 1.00, 1},
	.Frost_Lance       = {0.58, 0.93, 1.00, 1},
	.Call_Lightning    = {1.00, 0.92, 0.55, 1},
	.Thunderbolt       = {0.70, 0.84, 1.00, 1},
	.Gust              = {0.78, 0.96, 0.88, 1},
	.Stamina_To_Mana   = {0.42, 0.64, 1.00, 1},
	.Health_To_Stamina = {0.55, 0.88, 0.48, 1},
	.Friendly_Heal     = {0.50, 0.95, 0.60, 1},
}

client_hud_draw :: proc(gc: ^Game_Client) {
	world := &gc.client_world
	dt := f32(clamp(world.local_time - hud_state.time, 0, 0.1))
	hud_state.time = world.local_time

	#partial switch gc.phase {
	case .Playing:
		hud_playing(gc, dt)
	case .In_Menu:
		hud_match_header(world)
		hud_menu(gc)
	case:
		hud_lobby(gc)
	}
	hud_stats(gc)
	when WALLRUN_DEBUG {
		hud_wallrun_debug(gc)
	}
}

// ---- Pieces -----------------------------------------------------------------

@(private = "file")
hud_panel :: proc(r: Ui_Rect, fill := INK_SOLID, cut := CUT * 1.6) {
	ui_box(r, fill, cut)
	ui_frame(r, HAIRLINE, 1, cut)
}

// A key, drawn as a key. Returns its width.
@(private = "file")
hud_keycap :: proc(x, y: f32, key: string, color := BONE) -> f32 {
	style := Ui_Text_Style{size = 16, color = color, align = .Center}
	w := max(ui_text_width(key, style) + 14, 26)
	r := Ui_Rect{x, y - 13, w, 26}
	ui_box(r, {0.14, 0.145, 0.20, 0.95}, 4)
	ui_frame(r, ui_fade(color, 0.45), 1, 4)
	ui_text(x + w * 0.5, y, key, style)
	return w
}

// A key and what it does, on a strip of shade centred on `x`.
@(private = "file")
hud_key_hint :: proc(x, y: f32, before, key, after: string, color: Ui_Color) {
	style := Ui_Text_Style{size = 20, color = color, edge = 0.7}
	GAP :: f32(9)
	left := ui_text_width(before, style)
	right := ui_text_width(after, style)
	cap := max(ui_text_width(key, {size = 16}) + 14, 26)
	total := left + GAP + cap + GAP + right
	ui_box({x - total * 0.5 - 70, y - 19, total + 140, 38}, ui_fade(INK, 0.85), 0, 0.3)
	at := x - total * 0.5
	ui_text(at, y, before, style)
	hud_keycap(at + left + GAP, y, key, color)
	ui_text(at + left + GAP + cap + GAP, y, after, style)
}

// A line of advice under the header, on a strip that fades at both ends.
@(private = "file")
hud_notice :: proc(y: f32, text: string, color: Ui_Color) {
	style := Ui_Text_Style{size = 20, color = color, align = .Center, edge = 0.7}
	w := ui_text_width(text, style)
	ui_box({ui.w * 0.5 - w * 0.5 - 90, y - 17, w + 180, 34}, ui_fade(INK, 0.9), 0, 0.3)
	ui_text(ui.w * 0.5, y, text, style)
}

@(private = "file")
hud_bar :: proc(r: Ui_Rect, share: f32, color: Ui_Color, trail: f32 = 0) {
	ui_box(r, INK, 4)
	in_r := ui_inset(r, 2)
	frac := clamp(share, 0, 1)
	if trail > frac {
		ui_box({in_r.x, in_r.y, in_r.w * min(trail, 1), in_r.h}, {1, 0.88, 0.78, 0.65}, 3)
	}
	if frac > 0 {
		dark := Ui_Color{color.r * 0.62, color.g * 0.62, color.b * 0.62, color.a}
		ui_gradient({in_r.x, in_r.y, in_r.w * frac, in_r.h}, color, dark, 3)
	}
	ui_frame(r, HAIRLINE, 1, 4)
}

// Frame rate and connection numbers, small and out of the way.
@(private = "file")
hud_stats :: proc(gc: ^Game_Client) {
	style := Ui_Text_Style{size = 16, color = ui_fade(BONE, 0.72), edge = 0.7}
	stats := &gc.frame_stats
	line := fmt.tprintf("%.0f fps   %.1f ms", stats.last_fps, stats.frame_ms)
	if stats.gpu_ms > 0 {
		line = fmt.tprintf("%s   gpu %.2f ms", line, stats.gpu_ms)
	}
	ui_text(HUD_MARGIN, 26, line, style)
	if gc.phase == .Playing || gc.phase == .In_Menu {
		rate, total := client_prediction_stats(&gc.client_world.prediction)
		_, _, since := network_client_stats(&gc.network)
		style.color = ui_fade(BONE, 0.45)
		ui_text(HUD_MARGIN, 47, fmt.tprintf("corr %.1f%% (%d)   last pkt %.0f ms", rate * 100, total, since), style)
		ui_text(HUD_MARGIN, 68, fmt.tprintf("tick %d", gc.client_world.client_tick), style)
	}
}

// ---- Lobby and menu ---------------------------------------------------------

@(private = "file")
Key_Help :: struct {
	key, does: string,
}

@(private = "file")
CONTROLS := [?]Key_Help{
	{"W A S D", "move"},
	{"Shift", "sprint"},
	{"Space", "jump, on landing hop"},
	{"Ctrl", "crouch, slide"},
	{"1 - 5", "pick a spell"},
	{"LMB", "cast"},
	{"RMB", "track the target"},
	{"E", "gust"},
	{"C", "heal"},
	{"Z X", "transfers"},
	{"F", "hold: vacuum rocks"},
	{"G", "hold: shoot rocks"},
	{"Tab", "scoreboard"},
	{"Esc", "menu"},
}
#assert(HOTBAR_SLOTS == 5)   // the "1 - 5" above

// Every key on as many centred rows as it takes, the last ending at `bottom`.
@(private = "file")
hud_controls :: proc(bottom: f32) {
	style := Ui_Text_Style{size = 18, color = ASH, edge = 0.7}
	ROW :: f32(38)
	GAP :: f32(30)
	width :: proc(k: Key_Help, style: Ui_Text_Style) -> f32 {
		return max(ui_text_width(k.key, {size = 16}) + 14, 26) + 8 + ui_text_width(k.does, style)
	}
	room := min(ui.w - 2 * HUD_MARGIN, 1240)
	total: f32
	for k in CONTROLS {
		total += width(k, style) + GAP
	}
	rows := int(math.ceil(total / room))
	per_row := total / f32(rows)

	first := 0
	for row in 0 ..< rows {
		// Fill to an even share of the whole, so no row is left with one key.
		last := first
		w: f32
		for last < len(CONTROLS) {
			next := width(CONTROLS[last], style)
			if last > first && (w + next > room || (row < rows - 1 && w + next * 0.5 > per_row)) {
				break
			}
			w += next + GAP
			last += 1
		}
		x := ui.w * 0.5 - (w - GAP) * 0.5
		y := bottom - f32(rows - 1 - row) * ROW
		for k in CONTROLS[first:last] {
			x += hud_keycap(x, y, k.key, ASH) + 8
			x += ui_text(x, y, k.does, style) + GAP
		}
		first = last
	}
}

@(private = "file")
hud_lobby :: proc(gc: ^Game_Client) {
	cx := ui.w * 0.5
	ui_gradient({0, 0, ui.w, ui.h}, {0.02, 0.02, 0.04, 0.62}, {0.02, 0.02, 0.04, 0.84})

	top := (ui.h - 620) * 0.42
	ui_text(cx, top + 48, "NEXUS ARENA", {size = 88, color = BONE, font = .Title, align = .Center, tracking = 0.10, edge = 0.5})
	ui_box({cx - 260, top + 104, 520, 1}, ui_fade(GOLD, 0.7), 0, 1)
	ui_text(cx, top + 128, "three teams. seven pylons of ore. one golden tower.", {size = 21, color = ASH, align = .Center, edge = 0.6})

	title: string
	#partial switch gc.phase {
	case .Connecting: title = "SEARCHING FOR SERVER"
	case .Joining:    title = fmt.tprintf("JOINING %s", team_name(gc.chosen_team))
	case:             title = "CHOOSE YOUR TEAM"
	}
	ui_text(cx, top + 192, title, {size = 26, color = BONE, font = .Title, align = .Center, tracking = 0.12, edge = 0.5})

	if gc.phase == .Connecting {
		// Something that moves, so a slow answer does not look like a hang.
		ui_ring(cx, top + 256, 22, 3, ui_fade(BONE, 0.18))
		ui_ring(cx, top + 256, 22, 3, GOLD, f32(math.mod(gc.client_world.local_time * 0.8, 1)), 0.25)
	} else {
		hud_name_field(gc, cx, top + 248)
		CARD_W :: f32(300)
		CARD_GAP :: f32(20)
		x := cx - (3 * CARD_W + 2 * CARD_GAP) * 0.5
		for i in 0 ..< TEAM_COUNT {
			hud_team_card(gc, i, {x + f32(i) * (CARD_W + CARD_GAP), top + 296, CARD_W, 150})
		}
		hint := "press 1, 2 or 3, or click a team   -   Enter to change your name"
		if gc.name_editing {
			hint = "type a name, Enter when you are done   -   a blank name gets you one"
		}
		ui_text(cx, top + 474, hint, {size = 18, color = ASH, align = .Center, edge = 0.7})
		if gc.reject_timer > 0 {
			ui_text(cx, top + 504, hud_reject_text(gc.reject_reason), {size = 20, color = ALARM, align = .Center, edge = 0.7})
		}
	}
	hud_controls(ui.h - 36)
}

@(private = "file")
hud_reject_text :: proc(reason: Lobby_Reject) -> string {
	#partial switch reason {
	case .Server_Full:     return "the server is full"
	case .Invalid_Team:    return "invalid team"
	case .Address_Full:    return "too many players are already in from your address"
	case .Spectators_Full: return "every spectator place is taken"
	}
	return "that team is full or the most populated - pick another"
}

@(private = "file")
hud_name_field :: proc(gc: ^Game_Client, cx, cy: f32) {
	r := Ui_Rect{cx - 190, cy - 23, 380, 46}
	hot := gc.phase == .Team_Select && ui_hot(r, .Name)
	ui_box(r, hot ? INK_LIFT : INK_SOLID, CUT)
	ui_frame(r, gc.name_editing ? GOLD : HAIRLINE, gc.name_editing ? 2 : 1, CUT)
	ui_text(r.x + 16, cy, "NAME", {size = 16, color = SMOKE})

	name := string(gc.player_name.text[:gc.player_name.len])
	x := r.x + 74
	style := Ui_Text_Style{size = 22, color = BONE}
	if len(name) == 0 && !gc.name_editing {
		style.color = SMOKE
		name = "(unnamed)"
	}
	x += ui_text_fit(x, cy, r.w - 74 - 20, name, style)
	if gc.name_editing && math.mod(gc.client_world.local_time, 1) < 0.55 {
		ui_box({x + 3, cy - 12, 2, 24}, GOLD)
	}
}

hud_team_counts :: proc(gc: ^Game_Client, i: int) -> string {
	players, bots := int(gc.lobby.humans[i]), int(gc.lobby.bots[i])
	return fmt.tprintf("%d %s   %d %s", players, players == 1 ? "player" : "players", bots, bots == 1 ? "bot" : "bots")
}

@(private = "file")
hud_team_card :: proc(gc: ^Game_Client, i: int, r: Ui_Rect) {
	team := team_from_index(i)
	allowed := client_team_allowed(gc, team)
	picked := gc.phase == .Joining && gc.chosen_team == team
	color := ui_rgb(team_color(team))
	if !allowed {
		color = {0.42, 0.42, 0.45, 1}
	}
	hot := gc.phase == .Team_Select && ui_hot(r, Ui_Button(int(Ui_Button.Team_1) + i)) && allowed

	ui_box(r, INK_SOLID, 12)
	glow: f32 = picked || hot ? 0.34 : 0.13
	ui_gradient(r, ui_fade(color, 0.02), ui_fade(color, glow), 12)
	ui_frame(r, ui_fade(color, hot || picked ? 1 : 0.5), hot || picked ? 2 : 1, 12)

	cx := r.x + r.w * 0.5
	ui_text(cx, r.y + 38, team_name(team), {size = 32, color = color, font = .Title, align = .Center, tracking = 0.08})
	ui_text(cx, r.y + 76, hud_team_counts(gc, i),
		{size = 19, color = allowed ? BONE : SMOKE, align = .Center})
	if allowed {
		hud_keycap(cx - 13, r.y + 115, fmt.tprintf("%d", i + 1))
	} else {
		label := "most populated"
		style := Ui_Text_Style{size = 18, color = ASH}
		w := ui_text_width(label, style)
		ui_icon(.Lock, cx - w * 0.5 - 4, r.y + 114, 18, ASH)
		ui_text(cx - w * 0.5 + 12, r.y + 115, label, style)
	}
}

@(private = "file")
hud_menu :: proc(gc: ^Game_Client) {
	ui_box({0, 0, ui.w, ui.h}, {0.02, 0.02, 0.04, 0.55})
	ROW :: f32(56)
	W :: f32(560)
	h := 116 + (TEAM_COUNT + 1) * (ROW + 8) + 78
	p := Ui_Rect{ui.w * 0.5 - W * 0.5, max((ui.h - h) * 0.5, 144), W, h}
	hud_panel(p)
	ui_text(ui.w * 0.5, p.y + 46, "GAME MENU", {size = 32, color = BONE, font = .Title, align = .Center, tracking = 0.12})
	ui_box({p.x + 60, p.y + 82, W - 120, 1}, ui_fade(GOLD, 0.6), 0, 1)

	y := p.y + 104
	for i in 0 ..= TEAM_COUNT {
		r := Ui_Rect{p.x + 24, y, W - 48, ROW}
		y += ROW + 8
		spectate := i == TEAM_COUNT
		team := spectate ? Team_ID.Spectator : team_from_index(i)
		current := spectate ? gc.is_spectating : !gc.is_spectating && team == gc.client_world.local_team
		allowed := spectate || client_team_allowed(gc, team)
		color := ui_rgb(team_color(team))
		if spectate {
			color = ASH
		} else if !allowed && !current {
			color = SMOKE
		}
		hot := ui_hot(r, spectate ? .Spectate : Ui_Button(int(Ui_Button.Team_1) + i)) && allowed
		ui_box(r, hot ? INK_LIFT : Ui_Color{0.065, 0.068, 0.105, 0.9}, CUT)
		ui_box({r.x, r.y + CUT, 4, r.h - 2 * CUT}, color)
		ui_frame(r, hot || current ? ui_fade(color, 0.8) : HAIRLINE, 1, CUT)

		cy := r.y + r.h * 0.5
		hud_keycap(r.x + 18, cy, fmt.tprintf("%d", i + 1), allowed ? BONE : SMOKE)
		ui_text(r.x + 62, cy, spectate ? "Spectate" : fmt.tprintf("Join %s", team_name(team)), {size = 22, color = color})
		note := ""
		if !spectate && gc.have_lobby {
			note = hud_team_counts(gc, i)
		}
		if current {
			note = note == "" ? "current" : fmt.tprintf("%s   -   current", note)
		} else if !allowed {
			note = note == "" ? "most populated" : fmt.tprintf("%s   -   most populated", note)
		}
		ui_text(r.x + r.w - 18, cy, note, {size = 18, color = current ? BONE : ASH, align = .Right})
	}

	r := Ui_Rect{ui.w * 0.5 - 130, y + 8, 260, 46}
	hot := ui_hot(r, .Resume)
	ui_box(r, hot ? ui_fade(GOLD, 0.30) : ui_fade(GOLD, 0.14), CUT)
	ui_frame(r, ui_fade(GOLD, hot ? 1 : 0.6), 1, CUT)
	key := hud_keycap(r.x + 42, r.y + 23, "Esc", GOLD)
	ui_text(r.x + 42 + key + 12, r.y + 23, "Back to the game", {size = 20, color = GOLD})
	if gc.reject_timer > 0 {
		hud_notice(p.y + p.h + 24, hud_reject_text(gc.reject_reason), ALARM)
	}
	hud_controls(ui.h - 36)
}

// ---- Match header -----------------------------------------------------------

HEADER_W :: f32(594)

// The clock, the scores and the towers, top centre; the crusher top right.
@(private = "file")
hud_match_header :: proc(world: ^Client_World) {
	if !world.have_game_state {
		return
	}
	gs := &world.game_state
	cx := ui.w * 0.5
	left := cx - HEADER_W * 0.5

	clock := fmt.tprintf("%02d:%02d", int(gs.match_time) / 60, int(gs.match_time) % 60)
	clock_color := BONE
	switch Match_State(gs.match_state) {
	case .Waiting:
		clock = fmt.tprintf("WARMUP  %d", int(max(WARMUP_DURATION - gs.match_time, 0)))
		clock_color = GOLD
	case .Active:
	case .Ended:
		clock, clock_color = hud_result(gs)
	}
	ui_text(cx, 32, clock, {size = 32, color = clock_color, align = .Center, edge = 0.8})

	CHIP :: f32(194)
	for i in 0 ..< TEAM_COUNT {
		team := team_from_index(i)
		color := ui_rgb(team_color(team))
		mine := team == world.local_team
		r := Ui_Rect{left + f32(i) * (CHIP + 6), 58, CHIP, 36}
		ui_box(r, INK, CUT)
		if mine {
			ui_gradient(r, ui_fade(color, 0.10), ui_fade(color, 0.34), CUT)
			ui_frame(r, ui_fade(color, 0.9), 1, CUT)
		}
		ui_box({r.x + CUT, r.y + r.h - 3, r.w - 2 * CUT, 3}, color)
		cy := r.y + r.h * 0.5 - 1
		ui_text(r.x + 14, cy, team_name(team), {size = 18, color = color})
		ui_text(r.x + r.w - 14, cy, fmt.tprintf("%.0f", gs.essence[i]), {size = 23, color = BONE, align = .Right})
	}

	if gs.centre_open {
		hud_centre_race(world, {left, 102, HEADER_W, 30})
	} else {
		// Remaining mass, chips included. G is the golden tower in the centre,
		// then the near-lane towers and the far ones.
		CELL :: f32(78)
		GAP :: (HEADER_W - MAX_PYLONS * CELL) / (MAX_PYLONS - 1)
		for i in 0 ..< MAX_PYLONS {
			t := &world.towers.towers[i]
			color := ui_rgb(ore_color(tower_display_ore(t)))
			frac := tower_mass_frac(t)
			r := Ui_Rect{left + f32(i) * (CELL + GAP), 102, CELL, 26}
			ui_box(r, INK, 4)
			ui_box({r.x + 2, r.y + 2, (r.w - 4) * clamp(frac, 0, 1), r.h - 4}, ui_fade(color, 0.42), 3)
			ui_frame(r, ui_fade(color, 0.35), 1, 4)
			ui_text(r.x + 9, r.y + 13, i == 0 ? "G" : fmt.tprintf("%d", i), {size = 16, color = color, edge = 0.6})
			ui_text(r.x + r.w - 8, r.y + 13, fmt.tprintf("%d%%", int(frac * 100 + 0.5)), {size = 16, color = BONE, align = .Right, edge = 0.6})
		}
	}
	hud_wallet(world)
}

// Whose tower is on the stump and how much of it is up. From the moment the
// centre opens this is the only line that decides anything, so it takes the
// towers' place.
@(private = "file")
hud_centre_race :: proc(world: ^Client_World, r: Ui_Rect) {
	t := &world.towers.towers[0]
	holder := tower_holder(t)
	held := team_index(holder) >= 0
	color := held ? ui_rgb(team_color(holder)) : ASH
	ui_box(r, INK, CUT)
	ui_frame(r, ui_fade(GOLD, 0.7), 1, CUT)
	cy := r.y + r.h * 0.5
	x := r.x + 14
	x += ui_text(x, cy, "CENTRE", {size = 18, color = GOLD}) + 16
	if !held {
		ui_text(r.x + r.w * 0.5, cy, "unclaimed", {size = 18, color = ASH, align = .Center})
		return
	}
	end := r.x + r.w - 14
	end -= ui_text(end, cy, fmt.tprintf("%s  %d / %d", team_name(holder), t.live_count, t.max_count), {size = 18, color = color, align = .Right}) + 16
	pip := (end - x) / f32(max(t.max_count, 1))
	for i in 0 ..< int(t.max_count) {
		up := i < int(t.live_count)
		ui_box({x + f32(i) * pip, cy - 6, pip - 2, 12}, up ? color : ui_fade(BONE, 0.14))
	}
}

// What the local team's crusher has eaten and not yet turned into a body, one
// cell per ore. Enemy ore buys extra pushers that walk the *other* rival's
// lane, so a stack of Ember on Verdant's screen is a Tide problem, not an
// Ember one.
@(private = "file")
hud_wallet :: proc(world: ^Client_World) {
	team := team_index(world.local_team)
	if team < 0 {
		return
	}
	CELL :: f32(70)
	w := CELL * ORE_COUNT + 16
	r := Ui_Rect{ui.w - HUD_MARGIN - w, 20, w, 74}
	ui_box(r, INK, CUT)
	ui_frame(r, HAIRLINE, 1, CUT)
	ui_text(r.x + 12, r.y + 15, "CRUSHER", {size = 16, color = ASH})
	for k in 0 ..< ORE_COUNT {
		kind := ore_from_index(k)
		color := ui_rgb(ore_color(kind))
		cx := r.x + 8 + (f32(k) + 0.5) * CELL
		amount := int(world.game_state.wallets[team][k])
		number := fmt.tprintf("%d", amount)
		style := Ui_Text_Style{size = 21, color = amount > 0 ? BONE : SMOKE}
		nw := ui_text_width(number, style)
		ui_icon(.Ore, cx - nw * 0.5 - 3, r.y + 38, 17, color)
		ui_text(cx - nw * 0.5 + 9, r.y + 38, number, style)
		ui_text(cx, r.y + 59, ore_name(kind), {size = 16, color = color, align = .Center})
	}
}

// Taking a tower does not open a push; it turns the owner's waves into a
// repair crew. That is the one rule of this mode nobody guesses, so it is said
// out loud while a friendly tower is missing enough rock that the next wave
// will hop it, and again once the centre is the prize.
@(private = "file")
hud_objective :: proc(world: ^Client_World) {
	if !world.have_game_state {
		return
	}
	gs := &world.game_state
	Y :: f32(160)
	#partial switch Match_State(gs.match_state) {
	case .Waiting:
		hud_notice(Y, "mine rocks loose, hold F to vacuum them up, then hold G to shoot them into the crusher at your base", BONE)
		hud_notice(Y + 34, "every 10 ore crushed is a minion.  bring the golden tower down, then raise your own in its place", BONE)
	case .Active:
		if gs.centre_open {
			holder := tower_holder(&world.towers.towers[0])
			if team_index(holder) < 0 {
				hud_notice(Y, "the centre is open - the first whole tower there wins", GOLD)
			} else if holder == world.local_team {
				hud_notice(Y, "your tower is going up - keep your waves alive and their picks off it", GOLD)
			} else {
				hud_notice(Y, fmt.tprintf("%s is building the centre - knock it down before it is whole", team_name(holder)), ui_rgb(team_color(holder)))
			}
		} else if own := team_index(world.local_team); own >= 0 {
			near := own + 1
			far := own + 4
			if gs.towers[near].intact < PYLON_REBUILD_FRAC || gs.towers[far].intact < PYLON_REBUILD_FRAC {
				hud_notice(Y, "your waves are rebuilding the tower - flattening a lane stalls that team", {0.92, 0.84, 0.62, 1})
			}
		}
	}
}

@(private = "file")
hud_result :: proc(gs: ^Server_GameState_Packet) -> (text: string, color: Ui_Color) {
	if Match_Result(gs.match_result) == .Team_Wins {
		winner := Team_ID(gs.winner)
		return fmt.tprintf("%s WINS", team_name(winner)), ui_rgb(team_color(winner))
	}
	return "DRAW", BONE
}

@(private = "file")
hud_round_over :: proc(world: ^Client_World) {
	gs := &world.game_state
	if !world.have_game_state || Match_State(gs.match_state) != .Ended {
		return
	}
	text, color := hud_result(gs)
	y := ui.h * 0.30
	ui_box({ui.w * 0.5 - 520, y - 56, 1040, 112}, INK, 0, 0.7)
	ui_text(ui.w * 0.5, y, text, {size = 72, color = color, font = .Title, align = .Center, tracking = 0.10, edge = 0.6})
}

// ---- In play ----------------------------------------------------------------

@(private = "file")
hud_playing :: proc(gc: ^Game_Client, dt: f32) {
	world := &gc.client_world
	hud_match_header(world)
	if !input.key_tab {
		hud_round_over(world)
	}
	if gc.is_spectating {
		hud_notice(160, "SPECTATING", BONE)
		hud_key_hint(ui.w * 0.5, 200, "press", "Esc", "to open the menu and join a team", ASH)
		return
	}
	local := world.prediction.predicted_char

	hud_objective(world)
	hud_vitals(world, local, dt)
	hud_hotbar(gc, world, local)
	hud_rock_hint(world, local)
	if input.key_tab {
		// It covers the middle of the screen, so what belongs there waits, and
		// the count to respawning moves to where the rock hint is in life.
		bottom := hud_scoreboard(world)
		if bottom < ui.h - COMBAT_LOG_BOTTOM - MAX_COMBAT_LOG_LINES * COMBAT_LOG_ROW {
			hud_combat_log(world)
		}
		if local.dead {
			hud_notice(ui.h - 140, fmt.tprintf("respawning in %.0f", max(local.respawn_timer, 0)), ALARM)
		}
		return
	}
	hud_combat_log(world)
	if local.dead {
		cy := ui.h * 0.5
		ui_box({ui.w * 0.5 - 560, cy - 80, 1120, 160}, INK, 0, 0.7)
		ui_text(ui.w * 0.5, cy - 16, "YOU WERE UNMADE", {size = 60, color = ALARM, font = .Title, align = .Center, tracking = 0.08, edge = 0.6})
		ui_text(ui.w * 0.5, cy + 42, fmt.tprintf("respawning in %.0f", max(local.respawn_timer, 0)), {size = 24, color = BONE, align = .Center, edge = 0.7})
	} else {
		hud_crosshair(gc, world)
		hud_target(world, ui.h * 0.5 + 52)
	}
	if !platform_mouse_locked() {
		hud_notice(ui.h * 0.5 + 150, "click to capture the mouse", GOLD)
	}
}

// The crosshair, the wind-up closing around it, and whether the last shot
// landed. A hit is four pale ticks. A kill is red, longer and ringed, so the
// two never read alike.
@(private = "file")
hud_crosshair :: proc(gc: ^Game_Client, world: ^Client_World) {
	cx, cy := ui.w * 0.5, ui.h * 0.5
	dark := Ui_Color{0, 0, 0, 0.55}
	for pass in 0 ..< 2 {
		color := pass == 0 ? dark : BONE
		grow: f32 = pass == 0 ? 1 : 0
		ui_disc(cx, cy, 1.8 + grow, color)
		ui_line(cx - 11, cy, cx - 6, cy, 2 + 2 * grow, color)
		ui_line(cx + 6, cy, cx + 11, cy, 2 + 2 * grow, color)
		ui_line(cx, cy - 11, cx, cy - 6, 2 + 2 * grow, color)
		ui_line(cx, cy + 6, cx, cy + 11, 2 + 2 * grow, color)
	}

	if spell := gc.charging_spell; spell != .None {
		def := &SPELL_DEFS[spell]
		if def.payload != .Beam {
			// Letting go early does not stop it: the bar still fills, then fires.
			charge := spell_charge_frac(def, gc.charge_accum)
			color := charge >= 1 ? GOLD : ui_fade(CHARGE, charge < SPELL_MIN_CHARGE ? 0.6 : 1)
			ui_ring(cx, cy, 27, 5, {0, 0, 0, 0.35})
			ui_ring(cx, cy, 26, 3, color, 0, charge)
		}
	}

	ticks :: proc(cx, cy, from, to, thick: f32, color: Ui_Color) {
		D :: f32(0.70710678)
		for sx in ([2]f32{-1, 1}) {
			for sy in ([2]f32{-1, 1}) {
				ui_line(cx + sx * from * D, cy + sy * from * D, cx + sx * to * D, cy + sy * to * D, thick, color)
			}
		}
	}
	if world.kill_marker > 0.02 {
		k := world.kill_marker
		out := 16 + 8 * (1 - k)
		fade := min(k * 2, 1)
		ticks(cx, cy, out, out + 17, 6, {0, 0, 0, 0.5 * fade})
		ticks(cx, cy, out, out + 17, 3.5, ui_fade({1, 0.25, 0.2, 1}, fade))
		ui_ring(cx, cy, out + 22, 2, ui_fade({1, 0.25, 0.2, 1}, 0.8 * fade))
	} else if world.hit_marker > 0.02 {
		h := world.hit_marker
		out := 13 + 4 * h
		fade := min(h * 2, 1)
		ticks(cx, cy, out, out + 10, 4.5, {0, 0, 0, 0.5 * fade})
		ticks(cx, cy, out, out + 10, 2.5, ui_fade({1, 0.97, 0.86, 1}, fade))
	}
}

// Who the crosshair is holding. Nothing is drawn when there is no target, so
// the centre of the screen stays clear while the player is just moving around.
@(private = "file")
hud_target :: proc(world: ^Client_World, y: f32) {
	if world.target_id == INVALID_ENTITY {
		return
	}
	remote := &world.remote_entities[world.target_id]
	cx := ui.w * 0.5
	ui_text(cx, y, client_world_name(world, remote.id), {size = 20, color = ui_rgb(team_color(remote.team)), align = .Center, edge = 0.9})

	hp := remote.display_state.health
	frac := hp / HEALTH_MAX
	color := STAM_GREEN
	if frac <= 0.3 {
		color = ALARM
	} else if frac <= 0.6 {
		color = {1.0, 0.78, 0.32, 1}
	}
	hud_bar({cx - 85, y + 16, 170, 13}, frac, color)
	ui_text(cx + 94, y + 22, fmt.tprintf("%.0f", hp), {size = 17, color = BONE, edge = 0.9})
	if haul := carry_total(remote.carrying_ore); haul > 0 {
		ui_text(cx, y + 45, fmt.tprintf("haul %.0f / %.0f", haul, CARRY_CAPACITY_MAX),
			{size = 17, color = ui_rgb(ore_color(carry_dominant(remote.carrying_ore))), align = .Center, edge = 0.9})
	}
}

@(private = "file")
hud_vitals :: proc(world: ^Client_World, local: Character_State, dt: f32) {
	health := max(local.health, 0)
	if health >= hud_state.health_trail {
		hud_state.health_trail = health
	} else {
		hud_state.health_trail = max(hud_state.health_trail - HEALTH_TRAIL_PER_SEC * dt, health)
	}

	// Narrow enough to clear the hotbar on the smallest canvas.
	bar_x := HUD_MARGIN + 30
	w := min(320, (ui.w - HOTBAR_W) * 0.5 - bar_x - 20)
	row :: proc(icon: Ui_Icon, x, y, w, h, value, limit: f32, color: Ui_Color, size: f32, trail: f32 = 0) {
		ui_icon(icon, x - 16, y + h * 0.5, 20, color)
		hud_bar({x, y, w, h}, value / limit, color, trail / limit)
		ui_text(x + w - 10, y + h * 0.5, fmt.tprintf("%.0f", max(value, 0)), {size = size, color = BONE, align = .Right, edge = 0.9})
	}
	bottom := ui.h - HUD_MARGIN
	row(.Stamina, bar_x, bottom - 22, w, 22, local.stamina, STAMINA_MAX, STAM_GREEN, 17)
	row(.Mana, bar_x, bottom - 50, w, 22, local.mana, MANA_MAX, MANA_BLUE, 17)
	row(.Health, bar_x, bottom - 88, w, 32, local.health, HEALTH_MAX, HEALTH_RED, 24, hud_state.health_trail)

	// The haul sits with the vitals, not the combat log: a capacity readout
	// next to health is what you glance at while turning for home.
	y := bottom - 108
	if haul := carry_total(local.carrying_ore); haul > 0 {
		color := ore_color(carry_dominant(local.carrying_ore))
		glow := world.haul_pulse * world.haul_pulse
		lit := ui_rgb(color + vec3{glow, glow, glow} * 0.4)
		ui_icon(.Ore, bar_x - 16, y, 20, lit)
		hud_bar({bar_x, y - 6, w - 84, 12}, haul / CARRY_CAPACITY_MAX, lit)
		ui_text(bar_x + w, y, fmt.tprintf("%.0f / %.0f", haul, CARRY_CAPACITY_MAX), {size = 18, color = BONE, align = .Right, edge = 0.9})
		y -= 28
	}
	if local.slow_ticks > 0 {
		ui_text(bar_x, y, "SLOWED", {size = 18, color = FROST, edge = 0.9})
	}
}

// What a slot has to say for itself, worst news first, and nothing when there is
// no news. Its cooldown is drawn, not said.
@(private = "file")
Slot_Note :: struct {
	text:  string,
	color: Ui_Color,
	lit:   bool,     // could be cast right now
}

@(private = "file")
hud_slot_note :: proc(gc: ^Game_Client, world: ^Client_World, local: Character_State, spell: Spell_ID, have_strike_target: bool) -> Slot_Note {
	def := &SPELL_DEFS[spell]
	if spell == gc.charging_spell {
		if def.payload == .Beam {
			return {fmt.tprintf("-%.0f/s", def.beam_mana_per_sec), CHARGE, true}
		}
		return {fmt.tprintf("%.0f%%", spell_charge_frac(def, gc.charge_accum) * 100), CHARGE, true}
	}
	if gc.cooldowns[spell] > 0 {
		return {}
	}
	if def.payload == .Heal && !client_heal_has_work(world, local) {
		// Nothing to mend: say so rather than blaming the mana.
		return {"full hp", STAM_GREEN, false}
	}
	if def.payload == .Transfer && vital_can_spend(local, def.transfer_from, def.transfer_cost) && vital_full(local, def.transfer_to) {
		return {"full", STAM_GREEN, false}
	}
	if !spell_castable(spell, local, gc.cooldowns[spell]) {
		if def.payload == .Transfer {
			return {fmt.tprintf("%.0f %s", def.transfer_cost, vital_label(def.transfer_from)), MANA_BLUE, false}
		}
		return {fmt.tprintf("%.0f mp", def.mana_cost), MANA_BLUE, false}
	}
	if def.payload == .Strike && !have_strike_target {
		// Affordable and off cooldown, but nobody under the crosshair.
		return {"no target", ASH, false}
	}
	return {lit = true}
}

@(private = "file")
hud_slot :: proc(gc: ^Game_Client, r: Ui_Rect, spell: Spell_ID, key: string, note: Slot_Note, selected: bool, local_beam_lit: bool) {
	def := &SPELL_DEFS[spell]
	color := SPELL_COLORS[spell]
	cx, cy := r.x + r.w * 0.5, r.y + r.h * 0.5
	r := r
	if selected {
		r = ui_inset(r, -3)
	}
	ui_box(r, INK, CUT)
	if note.lit {
		ui_gradient(r, ui_fade(color, 0.03), ui_fade(color, selected ? 0.32 : 0.16), CUT)
	}
	if spell == gc.charging_spell {
		// The slot fills as the spell winds up. A beam has no wind-up, so it
		// flickers for as long as the server says it is burning.
		fill := spell_charge_frac(def, gc.charge_accum)
		alpha: f32 = 0.42
		if def.payload == .Beam {
			fill = 1
			alpha = local_beam_lit ? 0.38 + 0.14 * math.sin(f32(gc.client_world.local_time) * 40) : 0.12
		}
		h := (r.h - 4) * fill
		ui_box({r.x + 2, r.y + r.h - 2 - h, r.w - 4, h}, ui_fade(color, alpha), CUT - 2)
	}
	icon_color := note.lit ? color : Ui_Color{color.r * 0.5 + 0.12, color.g * 0.5 + 0.12, color.b * 0.5 + 0.12, 0.75}
	ui_icon(SPELL_ICONS[spell], cx, note.text == "" ? cy + 3 : cy - 1, r.w * (note.text == "" ? 0.54 : 0.46), icon_color)

	cd := gc.cooldowns[spell]
	if cd > 0 {
		if def.cooldown_sec > 0 {
			ui_wedge(ui_inset(r, 1), cd / def.cooldown_sec, {0.01, 0.01, 0.03, 0.72}, CUT)
		}
		// A quarter of a second is over before a number can be read.
		if def.cooldown_sec >= 1 {
			ui_text(cx, cy + 3, cd < 1 ? fmt.tprintf("%.1f", cd) : fmt.tprintf("%.0f", math.ceil(cd)),
				{size = r.w * 0.42, color = BONE, align = .Center, edge = 1})
		}
	}
	ui_frame(r, selected ? GOLD : ui_fade(BONE, note.lit ? 0.32 : 0.14), selected ? 2 : 1, CUT)
	ui_text(r.x + 7, r.y + 12, key, {size = 16, color = selected ? GOLD : ASH, edge = 0.9})
	ui_text(cx, r.y + r.h - 11, note.text, {size = 16, color = note.color, align = .Center, edge = 1})
	name := selected ? GOLD : (note.lit ? BONE : ASH)
	ui_text(cx, ui.h - 15, def.short_name, {size = 16, color = name, align = .Center, edge = 0.9})
}

// The number row, then the keys beside it: E drops a Gust, Z and X are the
// transfers, C winds the heal.
@(private = "file")
hud_hotbar :: proc(gc: ^Game_Client, world: ^Client_World, local: Character_State) {
	_, have_strike_target := client_world_strike_target(world)
	_, lit := client_world_local_beam(world)
	BOTTOM :: f32(30)   // room for the names under the slots
	x := ui.w * 0.5 - HOTBAR_W * 0.5
	for i in 0 ..< HOTBAR_SLOTS {
		spell := HOTBAR[i]
		note := hud_slot_note(gc, world, local, spell, have_strike_target)
		hud_slot(gc, {x, ui.h - BOTTOM - SLOT, SLOT, SLOT}, spell, fmt.tprintf("%d", i + 1), note, i == gc.selected_slot, lit)
		x += SLOT + SLOT_GAP
	}
	x += BAR_SPLIT - SLOT_GAP
	for bind in KEY_BINDS {
		note := hud_slot_note(gc, world, local, bind.spell, have_strike_target)
		hud_slot(gc, {x, ui.h - BOTTOM - KEY_SLOT, KEY_SLOT, KEY_SLOT}, bind.spell, bind.key, note, false, lit)
		x += KEY_SLOT + SLOT_GAP
	}
}

// One line over the hotbar saying what the vacuum key or the shoot key is good
// for right now, and nothing when neither is.
@(private = "file")
hud_rock_hint :: proc(world: ^Client_World, local: Character_State) {
	if local.dead || team_index(world.local_team) < 0 {
		return
	}
	x, y := ui.w * 0.5, ui.h - 140
	haul := carry_total(local.carrying_ore)
	to := crusher_position(world.local_team) - local.pos
	if haul > 0 && to.x * to.x + to.y * to.y < 12 * 12 {
		pulse := 0.88 + 0.12 * math.sin(f32(world.local_time) * 3)
		hud_key_hint(x, y, "hold", "G", "to shoot your rocks into the crusher", {0.88, 0.97, 0.55, pulse})
	} else if haul > CARRY_CAPACITY_MAX - CHUNK_ORE_BASE {
		hud_notice(y, "pack full - take it to the crusher in your base", GOLD)
	} else if client_rock_in_reach(world, local) {
		hud_key_hint(x, y, "hold", "F", "to vacuum up the rocks", BONE)
	}
}

// Recent combat, bottom right, out of the way of the crosshair, the vitals and
// the hotbar. Newest at the bottom, each line holding at full brightness and
// then fading rather than vanishing mid-read.
@(private = "file")
hud_combat_log :: proc(world: ^Client_World) {
	// Oldest first, so the list reads downward the way a log should.
	order: [MAX_COMBAT_LOG_LINES]int
	count := 0
	for i in 0 ..< MAX_COMBAT_LOG_LINES {
		if !world.combat_log[i].live {
			continue
		}
		pos := count
		for pos > 0 && world.combat_log[order[pos - 1]].age < world.combat_log[i].age {
			order[pos] = order[pos - 1]
			pos -= 1
		}
		order[pos] = i
		count += 1
	}

	right := ui.w - HUD_MARGIN
	bottom := ui.h - COMBAT_LOG_BOTTOM
	for k in 0 ..< count {
		line := &world.combat_log[order[k]]
		other := client_world_name(world, line.other_id)
		spell := SPELL_DEFS[line.spell_id].short_name

		text: string
		color: Ui_Color
		switch line.event_type {
		case .Damage_Dealt:
			text = fmt.tprintf("you hit %s for %d (%s)", other, line.damage, spell)
			color = {1.0, 0.84, 0.45, 1}
		case .Damage_Taken:
			if line.other_id == world.local_entity_id {
				// Self-inflicted: a hard landing carries no spell.
				text = line.spell_id == .None ? fmt.tprintf("the landing cost you %d", line.damage) : fmt.tprintf("your own %s hit you for %d", spell, line.damage)
			} else {
				text = fmt.tprintf("%s hit you for %d (%s)", other, line.damage, spell)
			}
			color = {1.0, 0.56, 0.48, 1}
		case .Kill:
			text = fmt.tprintf("you unmade %s", other)
			color = {0.62, 1.0, 0.54, 1}
		case .Death:
			text = fmt.tprintf("%s unmade you", other)
			color = ALARM
		}

		fade := clampf((COMBAT_LOG_HOLD_SEC + COMBAT_LOG_FADE_SEC - line.age) / COMBAT_LOG_FADE_SEC, 0, 1)
		y := bottom - f32(count - 1 - k) * COMBAT_LOG_ROW
		style := Ui_Text_Style{size = 18, color = ui_fade(color, fade), align = .Right, edge = 0.9}
		w := ui_text_width(text, style)
		ui_box({right - w - 14, y - 13, w + 20, 26}, ui_fade(INK, 0.7 * fade), 4)
		ui_text(right - 4, y, text, style)
	}
}

// Hold Tab for the whole match: everyone the roster knows about, a column per
// team. The roster is not interest-managed, so this is the real scoreline and
// not just the players who happen to be nearby. Returns where it ends.
@(private = "file")
hud_scoreboard :: proc(world: ^Client_World) -> (bottom: f32) {
	columns: [TEAM_COUNT][MAX_ENTITIES]Entity_ID
	counts: [TEAM_COUNT]int
	longest := 0
	for i in 1 ..< MAX_ENTITIES {
		slot := &world.roster[i]
		team := team_index(slot.team)
		if !slot.present || team < 0 {
			continue
		}
		// Most kills first, then fewest deaths.
		col := &columns[team]
		at := counts[team]
		for at > 0 {
			b := &world.roster[col[at - 1]]
			if slot.stats.kills < b.stats.kills || (slot.stats.kills == b.stats.kills && slot.stats.deaths >= b.stats.deaths) {
				break
			}
			col[at] = col[at - 1]
			at -= 1
		}
		col[at] = Entity_ID(i)
		counts[team] += 1
		longest = max(longest, counts[team])
	}
	if longest == 0 {
		return 0
	}

	COL :: f32(392)
	GAP :: f32(10)
	top: f32 = 190
	row := min(30, (ui.h - top - 150 - 92) / f32(longest))
	size := min(19, row * 0.8)
	p := Ui_Rect{ui.w * 0.5 - (3 * COL + 2 * GAP) * 0.5 - 12, top, 3 * COL + 2 * GAP + 24, 92 + row * f32(longest)}
	hud_panel(p)

	for t in 0 ..< TEAM_COUNT {
		team := team_from_index(t)
		color := ui_rgb(team_color(team))
		x := p.x + 12 + f32(t) * (COL + GAP)
		ui_gradient({x, p.y + 12, COL, 34}, ui_fade(color, 0.12), ui_fade(color, 0.30), CUT)
		ui_box({x + CUT, p.y + 43, COL - 2 * CUT, 3}, color)
		ui_text(x + 14, p.y + 28, team_name(team), {size = 21, color = color, font = .Title, tracking = 0.06})

		head := Ui_Text_Style{size = 16, color = ASH, align = .Right}
		K, D, DEALT, TAKEN :: f32(212), f32(250), f32(318), f32(382)
		y := p.y + 62
		ui_text(x + 14, y, "name", {size = 16, color = ASH})
		ui_text(x + K, y, "k", head)
		ui_text(x + D, y, "d", head)
		ui_text(x + DEALT, y, "dealt", head)
		ui_text(x + TAKEN, y, "taken", head)
		y += 14 + row * 0.5
		for id in columns[t][:counts[t]] {
			slot := &world.roster[id]
			ink := BONE
			if id == world.local_entity_id {
				ui_box({x + 4, y - row * 0.5 + 1, COL - 8, row - 2}, ui_fade(GOLD, 0.16), 4)
				ink = GOLD
			} else if slot.is_bot {
				ink = ASH
			}
			num := Ui_Text_Style{size = size, color = ink, align = .Right}
			ui_text_fit(x + 14, y, K - 14 - 34, client_world_name(world, id), {size = size, color = ink})
			ui_text(x + K, y, fmt.tprintf("%d", slot.stats.kills), num)
			ui_text(x + D, y, fmt.tprintf("%d", slot.stats.deaths), num)
			ui_text(x + DEALT, y, fmt.tprintf("%.0f", slot.stats.damage_dealt), num)
			ui_text(x + TAKEN, y, fmt.tprintf("%.0f", slot.stats.damage_taken), num)
			y += row
		}
	}
	return p.y + p.h
}

@(private = "file")
hud_wallrun_debug :: proc(gc: ^Game_Client) {
	c := gc.client_world.prediction.predicted_char
	w := c.wallrun
	state := c.slide.active ? "SLIDE" : (c.slide.crouched ? "CROUCH" : (c.on_ground ? "GROUND" : (w.active ? "WALL RUN" : (w.grace_ticks > 0 ? "GRACE" : "AIR"))))
	y: f32 = 210
	say :: proc(y: ^f32, text: string) {
		ui_text(HUD_MARGIN, y^, text, {size = 18, color = {0.35, 0.95, 0.85, 1}, edge = 0.9})
		y^ += 24
	}
	say(&y, fmt.tprintf("%s  XY speed %.2f m/s  normal (%.2f %.2f)  wall %.2fs  lock %d  grace %d",
		state, wallrun_speed(c.vel), w.normal.x, w.normal.y, f32(w.ticks) * SIMULATION_DT, w.lock_ticks, w.grace_ticks))
	say(&y, fmt.tprintf("slide %.2fs  cooldown %.2fs  jump buffer %d  air jumps %d/%d  Z speed %.2f m/s",
		f32(c.slide.ticks) * SIMULATION_DT, f32(c.slide.cooldown) * SIMULATION_DT, c.hop.buffer_ticks,
		AIR_JUMP.max_jumps - min(c.hop.air_jumps_used, AIR_JUMP.max_jumps), AIR_JUMP.max_jumps, c.vel.z))
	say(&y, fmt.tprintf("camera bank %.2f deg  (wall %.2f / strafe %.2f)",
		(gc.fx.roll + gc.fx.wall_roll) * 180 / PI_F32, gc.fx.wall_roll * 180 / PI_F32, gc.fx.roll * 180 / PI_F32))
	when WALLRUN_COURSE {
		say(&y, "COURSE: south parallel / east angled + short / north corner / west bend + segments")
	}
	when WALLRUN_GEOMETRY_DEMO == 6 {
		when WALLRUN_ORE_CHAIN_DEMO {
			say(&y, "ORE CHAIN: sprint north onto the first core, then chain jumps across all three cores")
		} else when WALLRUN_ORE_REVERSE_DEMO {
			say(&y, "ORE REVERSE: run south along the wall and around the core, then jump outward")
		} else when WALLRUN_ORE_SEAM_DEMO {
			say(&y, "ORE SEAM: follow the core onto the flat wall, then jump outward")
		} else {
			say(&y, "ORE: sprint off the platform toward the core, then jump outward")
		}
	}
}
