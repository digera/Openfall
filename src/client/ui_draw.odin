package main

// Drawing for the interface: text, boxes, rings, icons and lines, collected as
// one list of quads a frame that the backend draws in order over the scene
// (shaders/vk/hud.vert, hud.frag). hud.odin decides what goes where.
//
// Everything here is laid out in units, where one unit is a pixel on a 1080p
// screen, on a canvas ui.w units wide and ui.h tall. ui_begin picks how many
// pixels a unit is, so the layout keeps its proportions at every window size.
//
// Text is shaped and rasterised by Runa (third_party/runa) at the exact size it
// is drawn and kept in an atlas. The backend holds a copy of the atlas in a
// buffer and refreshes the rows ui_atlas_dirty_rows says have changed.

import "core:fmt"
import "core:math"
import "game:assets/fonts"
import "game:third_party/runa"
import "game:third_party/runa/raster"

UI_MAX_QUADS   :: 4096
UI_ATLAS_W     :: 2048   // ATLAS_W in hud.frag
UI_ATLAS_H     :: 2048
UI_ATLAS_BYTES :: UI_ATLAS_W * UI_ATLAS_H

// What a quad draws; hud.frag switches on the number.
Ui_Kind :: enum u32 {
	Glyph = 0,
	Box   = 1,
	Frame = 2,
	Ring  = 3,
	Wedge = 4,
	Icon  = 5,
	Line  = 6,
}

// icon() in hud.frag.
Ui_Icon :: enum u32 {
	Missile           = 0,
	Orb               = 1,
	Lance             = 2,
	Bolt              = 3,
	Thunder           = 4,
	Gust              = 5,
	Stamina_To_Mana   = 6,
	Health_To_Stamina = 7,
	Health            = 8,
	Mana              = 9,
	Stamina           = 10,
	Ore               = 11,
	Lock              = 12,
}

// One instance of the interface's pipeline (Quad in hud.vert).
Ui_Quad :: struct {
	rect:   [4]f32,   // x0 y0 x1 y1, pixels
	shape:  [4]f32,
	color:  u32,
	color2: u32,
	kind:   Ui_Kind,
	param:  f32,
}
#assert(size_of(Ui_Quad) == 48)

Ui_Rect :: struct {
	x, y, w, h: f32,
}

Ui_Font :: enum u8 {
	Body,
	Title,
}

Ui_Align :: enum u8 {
	Left,
	Center,
	Right,
}

// Straight alpha, 0 to 1.
Ui_Color :: [4]f32

// Things that can be clicked while the pointer is free.
Ui_Button :: enum u8 {
	None,
	Name,
	Team_1,
	Team_2,
	Team_3,
	Spectate,
	Resume,
}

@(private = "file")
Glyph_Key :: struct {
	gid:   runa.Glyph_ID,
	px:    u16,   // size in pixels
	font:  Ui_Font,
	subpx: u8,    // quarter pixels right of a whole one
}

@(private = "file")
Glyph :: struct {
	x, y, w, h: u16,       // atlas texels; no width for a glyph with nothing to draw
	bearing:    [2]f32,    // from the pen to its top left corner, y down
}

@(private = "file")
Hot_Rect :: struct {
	rect:   Ui_Rect,
	button: Ui_Button,
}

Ui :: struct {
	w, h:         f32,   // canvas, units
	scale:        f32,   // pixels per unit
	quads:        [UI_MAX_QUADS]Ui_Quad,
	count:        int,

	hot_rects:    [16]Hot_Rect,
	hot_count:    int,

	ready:        bool,
	fonts:        [Ui_Font]runa.Font,
	shapes:       runa.Cache,
	atlas:        runa.Atlas,
	glyphs:       map[Glyph_Key]Glyph,
	atlas_full:   bool,        // a glyph did not fit; start the atlas again next frame
	dirty_y0:     int,         // atlas rows written since the backend last asked
	dirty_y1:     int,
}

ui: Ui

// The layout tests (tests/ui_tests.odin) build with this on, to be told where
// every line of text and every solid panel went.
UI_AUDIT :: #config(UI_AUDIT, false)

when UI_AUDIT {
	Ui_Audit_Item :: struct {
		rect:  Ui_Rect,
		text:  string,   // empty for a panel
	}
	ui_audit: [dynamic]Ui_Audit_Item
}

// "tnum" and "wght" as OpenType packs them.
@(private = "file")
TNUM :: 0x746E756D
@(private = "file")
WEIGHT_AXIS :: runa.Axis_Tag(0x77676874)

// Digits all one width, so a number that is counting does not shuffle about.
@(private = "file")
TABULAR := [1]runa.Feature_Setting{{tag = TNUM, value = 1}}

// Height of a capital as a share of the text size. Both faces were drawn to it.
UI_CAP_HEIGHT :: f32(0.7)

// Shape results kept: a frame's worth of text many times over, but bounded,
// since every new value of a counter is a new entry.
@(private = "file")
SHAPE_CACHE_ENTRIES :: 1024

@(private = "file")
ui_init :: proc() {
	ui.ready = true
	err: runa.Error
	if ui.fonts[.Body], err = runa.font_load(fonts.BARLOW); err != .None {
		fmt.eprintfln("[UI] body font: %v", err)
	}
	if ui.fonts[.Title], err = runa.font_load(fonts.CINZEL); err != .None {
		fmt.eprintfln("[UI] title font: %v", err)
	}
	runa.font_set_variation(&ui.fonts[.Title], WEIGHT_AXIS, 700)
	ui.shapes = runa.cache_make(max_entries = SHAPE_CACHE_ENTRIES)
	ui.atlas = raster.atlas_make(UI_ATLAS_W, UI_ATLAS_H)
}

// Start a frame on a `width` by `height` pixel target.
ui_begin :: proc(width, height: f32) {
	if !ui.ready {
		ui_init()
	}
	if ui.atlas_full {
		raster.atlas_destroy(&ui.atlas)
		ui.atlas = raster.atlas_make(UI_ATLAS_W, UI_ATLAS_H)
		clear(&ui.glyphs)
		ui.atlas_full = false
	}
	// In proportion down to three quarters. Past that text would be too small
	// to read, so the canvas gives up room instead, until it is 1280 by 720
	// units and there is no more to give.
	scale := min(width / 1920, height / 1080)
	ui.scale = max(scale, min(0.75, width / 1280, height / 720))
	ui.w = width / ui.scale
	ui.h = height / ui.scale
	ui.count = 0
	ui.hot_count = 0
}

// The whole atlas as the backend's buffer holds it, UI_ATLAS_BYTES long. Nil
// until the first glyph has been drawn.
ui_atlas_pixels :: proc() -> []u8 {
	if len(ui.atlas.pages_alpha) == 0 {
		return nil
	}
	return ui.atlas.pages_alpha[0].pixels
}

// Rows [y0, y1) of the atlas have changed since the last call.
ui_atlas_dirty_rows :: proc() -> (y0, y1: int) {
	y0, y1 = ui.dirty_y0, ui.dirty_y1
	ui.dirty_y0, ui.dirty_y1 = 0, 0
	return
}

// ---- Colour -----------------------------------------------------------------

ui_rgb :: proc(c: vec3, alpha: f32 = 1) -> Ui_Color {
	return {c.x, c.y, c.z, alpha}
}

ui_fade :: proc(c: Ui_Color, alpha: f32) -> Ui_Color {
	return {c.r, c.g, c.b, c.a * alpha}
}

@(private = "file")
ui_pack :: proc(c: Ui_Color) -> u32 {
	to_u8 :: proc(v: f32) -> u32 {
		return u32(clamp(v, 0, 1) * 255 + 0.5)
	}
	return to_u8(c.r) | to_u8(c.g) << 8 | to_u8(c.b) << 16 | to_u8(c.a) << 24
}

// ---- Shapes -----------------------------------------------------------------

@(private = "file")
ui_push :: proc(q: Ui_Quad) {
	if ui.count < UI_MAX_QUADS {
		ui.quads[ui.count] = q
		ui.count += 1
	}
}

// Edges land on whole pixels, so a one-pixel line is one pixel everywhere.
@(private = "file")
ui_snap :: proc(r: Ui_Rect) -> [4]f32 {
	return {
		math.round(r.x * ui.scale), math.round(r.y * ui.scale),
		math.round((r.x + r.w) * ui.scale), math.round((r.y + r.h) * ui.scale),
	}
}

ui_inset :: proc(r: Ui_Rect, by: f32) -> Ui_Rect {
	return {r.x + by, r.y + by, r.w - 2 * by, r.h - 2 * by}
}

// A filled box. `cut` takes its corners off, and `fade` dissolves that share
// of each half towards its left and right ends.
ui_box :: proc(r: Ui_Rect, color: Ui_Color, cut: f32 = 0, fade: f32 = 0) {
	ui_gradient(r, color, color, cut, fade)
}

ui_gradient :: proc(r: Ui_Rect, top, bottom: Ui_Color, cut: f32 = 0, fade: f32 = 0) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	when UI_AUDIT {
		if min(top.a, bottom.a) > 0.9 {
			append(&ui_audit, Ui_Audit_Item{rect = r})
		}
	}
	ui_push({rect = ui_snap(r), shape = {cut * ui.scale, 0, fade, 0}, color = ui_pack(top), color2 = ui_pack(bottom), kind = .Box})
}

ui_frame :: proc(r: Ui_Rect, color: Ui_Color, thickness: f32 = 1, cut: f32 = 0) {
	ui_push({rect = ui_snap(r), shape = {cut * ui.scale, max(math.round(thickness * ui.scale), 1), 0, 0}, color = ui_pack(color), kind = .Frame})
}

// Part of a circle: `sweep` turns clockwise from `start`, which is measured
// from straight up.
ui_ring :: proc(x, y, radius, thickness: f32, color: Ui_Color, start: f32 = 0, sweep: f32 = 1) {
	r := radius * ui.scale + 1
	cx, cy := x * ui.scale, y * ui.scale
	ui_push({
		rect  = {cx - r, cy - r, cx + r, cy + r},
		shape = {thickness * ui.scale, start, sweep, 0},
		color = ui_pack(color),
		kind  = .Ring,
	})
}

ui_disc :: proc(x, y, radius: f32, color: Ui_Color) {
	ui_ring(x, y, radius, radius, color)
}

// The share of a cooldown still to run, as a wedge that closes clockwise.
ui_wedge :: proc(r: Ui_Rect, left: f32, color: Ui_Color, cut: f32 = 0) {
	ui_push({rect = ui_snap(r), shape = {cut * ui.scale, 0, 0, 0}, color = ui_pack(color), kind = .Wedge, param = clamp(left, 0, 1)})
}

// Centred on x, y.
ui_icon :: proc(icon: Ui_Icon, x, y, size: f32, color: Ui_Color) {
	h := size * 0.5
	ui_push({rect = ui_snap({x - h, y - h, size, size}), shape = {f32(u32(icon)), 0, 0, 0}, color = ui_pack(color), kind = .Icon})
}

ui_line :: proc(x0, y0, x1, y1, thickness: f32, color: Ui_Color) {
	s := ui.scale
	pad := thickness * 0.5 + 1 / s
	r := [4]f32{
		(min(x0, x1) - pad) * s, (min(y0, y1) - pad) * s,
		(max(x0, x1) + pad) * s, (max(y0, y1) + pad) * s,
	}
	cx, cy := (r[0] + r[2]) * 0.5, (r[1] + r[3]) * 0.5
	ui_push({
		rect  = r,
		shape = {x0 * s - cx, y0 * s - cy, x1 * s - cx, y1 * s - cy},
		color = ui_pack(color),
		kind  = .Line,
		param = max(thickness * s, 1),
	})
}

// ---- Text -------------------------------------------------------------------

Ui_Text_Style :: struct {
	size:     f32,        // units
	color:    Ui_Color,
	font:     Ui_Font,
	align:    Ui_Align,
	tracking: f32,        // extra space after each letter, as a share of the size
	edge:     f32,        // how dark an outline it gets, for text straight on the scene
}

@(private = "file")
ui_text_px :: proc(size: f32) -> f32 {
	return max(math.round(size * ui.scale), 6)
}

@(private = "file")
ui_shape :: proc(text: string, style: Ui_Text_Style) -> []runa.Shaped_Glyph {
	return runa.shape_text_cached(&ui.fonts[style.font], text, ui_text_px(style.size), &ui.shapes, features = TABULAR[:])
}

// Width in units.
ui_text_width :: proc(text: string, style: Ui_Text_Style) -> f32 {
	width: f32
	glyphs := ui_shape(text, style)
	for g in glyphs {
		width += g.x_advance
	}
	if len(glyphs) > 1 {
		width += f32(len(glyphs) - 1) * style.tracking * ui_text_px(style.size)
	}
	return width / ui.scale
}

// One line of text with its capitals centred on `y`, so it sits in the middle
// of a row whatever its size. Returns its width.
ui_text :: proc(x, y: f32, text: string, style: Ui_Text_Style) -> f32 {
	if text == "" {
		return 0
	}
	width := ui_text_width(text, style)
	left := x
	switch style.align {
	case .Left:
	case .Center: left -= width * 0.5
	case .Right:  left -= width
	}
	px := ui_text_px(style.size)
	when UI_AUDIT {
		cap := px * UI_CAP_HEIGHT / ui.scale
		append(&ui_audit, Ui_Audit_Item{rect = {left, y - cap * 0.5, width, cap}, text = text})
	}
	pen := left * ui.scale
	baseline := math.round(y * ui.scale + px * UI_CAP_HEIGHT * 0.5)
	color := ui_pack(style.color)
	for g in ui_shape(text, style) {
		at := pen + g.x_offset
		whole := math.floor(at)
		// Small text needs the quarter pixels to be spaced evenly. Large text
		// does not, and four copies of it would fill the atlas.
		subpx := px < 32 ? u8((at - whole) * 4) : 0
		glyph := ui_glyph({gid = g.glyph_id, px = u16(px), font = style.font, subpx = subpx})
		if glyph.w > 0 {
			x0 := whole + glyph.bearing.x
			y0 := baseline + g.y_offset + glyph.bearing.y
			margin: f32 = style.edge > 0 ? 2 : 0   // the outline is drawn outside the glyph
			ui_push({
				rect  = {x0 - margin, y0 - margin, x0 + f32(glyph.w) + margin, y0 + f32(glyph.h) + margin},
				shape = {f32(glyph.x), f32(glyph.y), f32(glyph.w), f32(glyph.h)},
				color = color,
				kind  = .Glyph,
				param = style.edge,
			})
		}
		pen += g.x_advance + style.tracking * px
	}
	return width
}

// The same, shortened with dots until it is no wider than `room`. Names are
// the only text whose length is not ours to choose.
ui_text_fit :: proc(x, y, room: f32, text: string, style: Ui_Text_Style) -> f32 {
	if ui_text_width(text, style) <= room {
		return ui_text(x, y, text, style)
	}
	for n := len(text) - 1; n > 0; n -= 1 {
		short := fmt.tprintf("%s...", text[:n])
		if ui_text_width(short, style) <= room {
			return ui_text(x, y, short, style)
		}
	}
	return 0
}

@(private = "file")
ui_glyph :: proc(key: Glyph_Key) -> Glyph {
	if g, ok := ui.glyphs[key]; ok {
		return g
	}
	slot, err := runa.raster_glyph(&ui.fonts[key.font], key.gid, f32(key.px), key.subpx, &ui.atlas)
	g: Glyph
	if err == .None && slot.px_size.x > 0 {
		if slot.page_index > 0 {
			// The backend has room for one page. Leave the glyph out this
			// frame, and start over on the next.
			ui.atlas_full = true
			return {}
		}
		g = {
			x       = u16(math.round(slot.uv_rect[0] * UI_ATLAS_W)),
			y       = u16(math.round(slot.uv_rect[1] * UI_ATLAS_H)),
			w       = slot.px_size.x,
			h       = slot.px_size.y,
			bearing = slot.bearing,
		}
		if ui.dirty_y1 == 0 {
			ui.dirty_y0 = int(g.y)
		}
		ui.dirty_y0 = min(ui.dirty_y0, int(g.y))
		ui.dirty_y1 = max(ui.dirty_y1, int(g.y) + int(g.h))
	}
	ui.glyphs[key] = g
	return g
}

// ---- Buttons ----------------------------------------------------------------

// Make `r` clickable this frame. Returns whether the pointer is on it.
ui_hot :: proc(r: Ui_Rect, button: Ui_Button) -> bool {
	if ui.hot_count < len(ui.hot_rects) {
		ui.hot_rects[ui.hot_count] = {r, button}
		ui.hot_count += 1
	}
	return !platform_mouse_locked() && ui_button_at(input.mouse_x, input.mouse_y) == button
}

// What is under a pixel, going by the last frame drawn.
ui_button_at :: proc(px, py: f32) -> Ui_Button {
	if ui.scale <= 0 {
		return .None
	}
	x, y := px / ui.scale, py / ui.scale
	for h in ui.hot_rects[:ui.hot_count] {
		if x >= h.rect.x && x < h.rect.x + h.rect.w && y >= h.rect.y && y < h.rect.y + h.rect.h {
			return h.button
		}
	}
	return .None
}
