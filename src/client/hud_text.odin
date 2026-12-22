package main

// HUD text (see src/client/hud.odin): a cursor on a grid of HUD_CELL_PX
// cells, collecting one glyph per visible character for the frame.
// The backend draws hud_state.glyphs as instanced 8x8 quads (shaders/vk/hud.vert).

HUD_MAX_GLYPHS    :: 8192
HUD_CELL_PX       :: f32(16)   // 8x8 glyphs drawn at twice their size
HUD_ORIGIN_CELLS  :: f32(1)
HUD_TAB_CELLS     :: 4

// One HUD character (shaders/vk/hud.vert).
Hud_Glyph :: struct {
	cell:  [2]f32,
	code:  u32,
	color: u32,
}

Hud_State :: struct {
	cursor: [2]f32,
	color:  u32,
	glyphs: [HUD_MAX_GLYPHS]Hud_Glyph,
	count:  int,
}

hud_state: Hud_State

hud_begin :: proc(width, height: f32) -> (cols, rows: f32) {
	hud_state.count = 0
	hud_state.cursor = {HUD_ORIGIN_CELLS, HUD_ORIGIN_CELLS}
	hud_state.color = 0xFFFFFFFF
	return width / HUD_CELL_PX - 2 * HUD_ORIGIN_CELLS, height / HUD_CELL_PX - 2 * HUD_ORIGIN_CELLS
}

hud_pos :: proc(col, row: f32) {
	hud_state.cursor = {HUD_ORIGIN_CELLS + col, HUD_ORIGIN_CELLS + row}
}

hud_color3f :: proc(r, g, b: f32) {
	to_u8 :: proc(v: f32) -> u32 {
		return u32(clamp(v, 0, 1) * 255 + 0.5)
	}
	hud_state.color = to_u8(r) | to_u8(g) << 8 | to_u8(b) << 16 | 0xFF << 24
}

hud_puts :: proc(text: string) {
	for i in 0 ..< len(text) {
		hud_putc(text[i])
	}
}

hud_putc :: proc(c: u8) {
	s := &hud_state
	switch c {
	case '\n':
		s.cursor = {HUD_ORIGIN_CELLS, s.cursor.y + 1}
	case '\r':
		s.cursor.x = HUD_ORIGIN_CELLS
	case '\t':
		col := s.cursor.x - HUD_ORIGIN_CELLS
		s.cursor.x = HUD_ORIGIN_CELLS + f32((int(col) / HUD_TAB_CELLS + 1) * HUD_TAB_CELLS)
	case:
		if c != ' ' && s.count < HUD_MAX_GLYPHS {
			s.glyphs[s.count] = {cell = s.cursor, code = u32(c), color = s.color}
			s.count += 1
		}
		s.cursor.x += 1
	}
}
