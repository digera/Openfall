package main

// Lays out every screen in ui_states.odin at many window sizes and checks that
// all of its text is on screen, large enough, and clear of other text; then
// that hit and kill markers follow the server's combat events exactly. No
// window and no GPU: the platform and the renderer are the stubs below.

import "base:runtime"
import "core:testing"

Client_Renderer :: struct {}
client_renderer_init :: proc(r: ^Client_Renderer) {}
client_renderer_draw :: proc(r: ^Client_Renderer, gc: ^Game_Client) {}
client_renderer_shutdown :: proc(r: ^Client_Renderer) {}

mouse_locked: bool
platform_run :: proc(title: cstring, width, height: i32) {}
platform_frame_duration :: proc() -> f64 { return 0 }
platform_mouse_locked :: proc() -> bool { return mouse_locked }
platform_lock_mouse :: proc(lock: bool) { mouse_locked = lock }

UI_SIZES := [?][2]f32{
	{1920, 1080}, {2560, 1440}, {3840, 2160}, {1280, 720}, {1366, 768}, {1600, 900},
	{1920, 1200}, {1280, 800}, {1024, 768}, {3440, 1440}, {2560, 1080}, {1100, 900}, {960, 540},
}

// Smallest text allowed, in pixels, at 1280 by 720 and up.
UI_MIN_TEXT_PX :: 11.5

@(private = "file")
overlap :: proc(a, b: Ui_Rect, slack: f32) -> bool {
	return a.x + slack < b.x + b.w && b.x + slack < a.x + a.w && a.y + slack < b.y + b.h && b.y + slack < a.y + a.h
}

@(private = "file")
inside :: proc(a, b: Ui_Rect) -> bool {
	return a.x >= b.x && a.y >= b.y && a.x + a.w <= b.x + b.w && a.y + a.h <= b.y + b.h
}

@(test)
ui_text_is_never_cut_or_overlapped :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()   // the interface outlives a test
	when UI_AUDIT {
		gc := &game_client
		for state in Ui_State {
			ui_state_set(gc, state)
			for size in UI_SIZES {
				clear(&ui_audit)
				ui_begin(size.x, size.y)
				client_hud_draw(gc)
				testing.expectf(t, ui.count > 0 && ui.count < UI_MAX_QUADS, "%v at %v: %d quads", state, size, ui.count)
				screen := Ui_Rect{0, 0, ui.w, ui.h}
				for a, i in ui_audit {
					if a.text == "" {
						continue
					}
					testing.expectf(t, inside(a.rect, screen), "%v at %v: %q is off screen: %v", state, size, a.text, a.rect)
					if size.x >= 1280 && size.y >= 720 {
						px := a.rect.h * ui.scale / UI_CAP_HEIGHT
						testing.expectf(t, px >= UI_MIN_TEXT_PX, "%v at %v: %q is %.1f px", state, size, a.text, px)
					}
					// A solid panel drawn later hides what is under it. Half
					// hidden is as bad as overlapped.
					hidden := false
					for b in ui_audit[i + 1:] {
						if b.text == "" && overlap(a.rect, b.rect, 0.5) {
							testing.expectf(t, inside(a.rect, b.rect), "%v at %v: a panel cuts %q", state, size, a.text)
							hidden = true
						}
					}
					if hidden {
						continue
					}
					for b in ui_audit[i + 1:] {
						if b.text != "" {
							testing.expectf(t, !overlap(a.rect, b.rect, 0.5), "%v at %v: %q overlaps %q", state, size, a.text, b.text)
						}
					}
				}
			}
		}
	}
}

// Holding Tab must not hide who won or how long until the player is back.
@(test)
the_scoreboard_leaves_the_news_showing :: proc(t: ^testing.T) {
	when UI_AUDIT {
		context.allocator = runtime.heap_allocator()
		gc := &game_client
		for want in ([]struct{state: Ui_State, text: string}{{.Scoreboard_Dead, "respawning in 5"}, {.Scoreboard_Over, "VERDANT WINS"}}) {
			ui_state_set(gc, want.state)
			clear(&ui_audit)
			ui_begin(1280, 720)
			client_hud_draw(gc)
			shown := 0
			for a, i in ui_audit {
				if a.text != want.text {
					continue
				}
				shown += 1
				for b in ui_audit[i + 1:] {
					testing.expectf(t, b.text != "" || !overlap(a.rect, b.rect, 0.5), "%v: %q is covered", want.state, a.text)
				}
			}
			testing.expectf(t, shown == 1, "%v: %q is drawn %d times", want.state, want.text, shown)
		}
	}
}

@(test)
ui_glyphs_all_fit_the_atlas :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()   // the interface outlives a test
	gc := &game_client
	for size in ([][2]f32{{3840, 2160}, {1920, 1080}}) {
		ui.atlas_full = true   // start from an empty one
		for state in Ui_State {
			ui_state_set(gc, state)
			ui_begin(size.x, size.y)
			client_hud_draw(gc)
			testing.expectf(t, !ui.atlas_full, "the atlas filled up by %v at %v", state, size)
		}
	}
}

@(test)
ui_buttons_answer_where_they_are_drawn :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator()   // the interface outlives a test
	gc := &game_client
	for size in UI_SIZES {
		ui_state_set(gc, .Pick_Team)
		ui_begin(size.x, size.y)
		client_hud_draw(gc)
		for button in ([]Ui_Button{.Name, .Team_1, .Team_2, .Team_3}) {
			found := false
			for y := f32(2); y < size.y && !found; y += 8 {
				for x := f32(2); x < size.x && !found; x += 8 {
					found = ui_button_at(x, y) == button
				}
			}
			testing.expectf(t, found, "%v cannot be clicked at %v", button, size)
		}
		testing.expect(t, ui_button_at(1, 1) == .None)

		ui_state_set(gc, .Fight)
		ui_begin(size.x, size.y)
		client_hud_draw(gc)
		testing.expect(t, ui.hot_count == 0, "nothing is clickable in play")
	}
}

// ---- Hit feedback -------------------------------------------------------------

@(private = "file")
hear :: proc(world: ^Client_World, tick: u32, events: ..Snapshot_Combat_Event) {
	snap := new(Server_Snapshot_Packet, context.temp_allocator)
	snap.tick_id = tick
	for e, i in events {
		snap.combat_events[i] = e
	}
	snap.combat_event_count = u8(len(events))
	client_world_apply_snapshot(world, snap)
}

@(private = "file")
quiet :: proc(world: ^Client_World) {
	world.hit_marker = 0
	world.kill_marker = 0
}

@(test)
markers_follow_combat_events :: proc(t: ^testing.T) {
	world := new(Client_World)
	defer free(world)
	client_world_init(world)
	world.local_entity_id = 1

	hit := Snapshot_Combat_Event{seq = 9, event_type = .Damage_Dealt, other_id = 4, spell_id = .Frost_Lance, damage = 68}
	hear(world, 1, hit)
	testing.expect(t, world.hit_marker == 1 && world.hits_landed == 1, "a hit shows")
	testing.expect(t, world.kill_marker == 0, "and is not a kill")

	quiet(world)
	for tick in u32(2) ..< 40 {
		hear(world, tick, hit)
	}
	testing.expect(t, world.hit_marker == 0 && world.hits_landed == 1, "the server repeating it does not")

	hit.damage += 68
	hear(world, 40, hit)
	testing.expect(t, world.hit_marker == 1 && world.hits_landed == 2, "a second hit added to the first does")

	quiet(world)
	hear(world, 41, hit, {seq = 10, event_type = .Damage_Taken, other_id = 4, spell_id = .Arcane_Orb, damage = 30})
	testing.expect(t, world.hit_marker == 0, "being hit is not hitting")

	hear(world, 42, hit, {seq = 11, event_type = .Kill, other_id = 4, spell_id = .Frost_Lance})
	testing.expect(t, world.kill_marker == 1 && world.kills_landed == 1, "a kill shows")
}

// Eight events fit a snapshot and five lines fit the log. The three pushed out
// come round again in the next snapshot and must not count twice.
@(test)
a_crowded_log_does_not_repeat_hits :: proc(t: ^testing.T) {
	world := new(Client_World)
	defer free(world)
	client_world_init(world)
	events: [MAX_SNAPSHOT_COMBAT_EVENTS]Snapshot_Combat_Event
	for &e, i in events {
		e = {seq = u8(i + 1), event_type = .Damage_Dealt, other_id = Entity_ID(i + 2), spell_id = .Arcane_Orb, damage = 40}
	}
	for tick in u32(1) ..< 40 {
		hear(world, tick, ..events[:])
		client_world_update(world, 1.0 / 30)
	}
	testing.expectf(t, world.hits_landed == len(events), "%d hits heard, not %d", world.hits_landed, len(events))
}

// The server repeats an event for a second and a half. Snapshots that stop for a
// while and come back inside that must not ring it again.
@(test)
a_gap_in_snapshots_does_not_repeat_hits :: proc(t: ^testing.T) {
	world := new(Client_World)
	defer free(world)
	client_world_init(world)
	hit := Snapshot_Combat_Event{seq = 3, event_type = .Damage_Dealt, other_id = 4, spell_id = .Arcane_Orb, damage = 55}
	kill := Snapshot_Combat_Event{seq = 4, event_type = .Kill, other_id = 4, spell_id = .Arcane_Orb}
	hear(world, 1, hit, kill)
	for _ in 0 ..< 60 {
		client_world_update(world, 1.0 / 60)
	}
	hear(world, 61, hit, kill)
	testing.expectf(t, world.hits_landed == 1 && world.kills_landed == 1, "%d hits, %d kills", world.hits_landed, world.kills_landed)
}

// Sequence numbers are a byte and shared by the whole match, so one comes
// round again while its last use is still on screen.
@(test)
a_reused_sequence_number_is_a_new_hit :: proc(t: ^testing.T) {
	world := new(Client_World)
	defer free(world)
	client_world_init(world)
	hear(world, 1, Snapshot_Combat_Event{seq = 7, event_type = .Damage_Dealt, other_id = 4, spell_id = .Arcane_Orb, damage = 55})
	for tick in u32(2) ..< 40 {
		hear(world, tick)
		client_world_update(world, 1.0 / 30)
	}
	quiet(world)
	hear(world, 40, Snapshot_Combat_Event{seq = 7, event_type = .Damage_Dealt, other_id = 4, spell_id = .Arcane_Orb, damage = 20})
	testing.expect(t, world.hit_marker == 1 && world.hits_landed == 2)
}

// A shot bursting beside someone is not a hit. The client used to guess that it
// was, from the distance.
@(test)
a_near_miss_is_not_a_hit :: proc(t: ^testing.T) {
	world := new(Client_World)
	defer free(world)
	client_world_init(world)
	world.local_entity_id = 1
	remote := &world.remote_entities[4]
	remote.id = 4
	remote.active = true
	snap := new(Server_Snapshot_Packet, context.temp_allocator)
	snap.tick_id = 1
	snap.projectile_count = 1
	snap.projectiles[0] = {id = 5, owner_id = 1, spell_id = .Arcane_Missile, pos = {0.5, 0, 1}}
	client_world_apply_snapshot(world, snap)
	hear(world, 2)   // gone: it burst
	testing.expect(t, world.projectile_count == 0)
	testing.expect(t, world.hit_marker == 0)
}
