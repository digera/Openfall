package main

import "core:math"

// What each part of the screen has to test.
//
// The scene shader works every pixel out from scratch, and most of what it
// could test is nowhere near any one pixel. So the screen is cut into tiles,
// and each tile gets a bit for every object or glow that could show in it and
// a bit for every light that could reach what is seen in it. A pixel walks the
// bits of its own tile, and most tiles have few or none. Rocks have a mask of
// their own, filled as they are packed (render_rocks.odin).
//
// A bound here has to cover everything the shader draws for that thing: one
// that is too small shows as a square cut out of a glow, and one that is too
// large only costs time. The reaches below are twins of numbers in
// shaders/scene.glsl and have to change with them.

// Twins of TILES_* in shaders/scene.glsl.
TILES_X :: 32
TILES_Y :: 18

Tile_Masks :: [TILES_X * TILES_Y][4]u32

// Where one kind of thing has its bits in a tile's mask: which word, the first
// bit, and one bit for each slot of its records.
Tile_Field :: struct {
	word, shift, count: int,
}

// Fields of object_tiles, twins of the TILE_* constants in shaders/scene.glsl.
TILE_WISPS     :: Tile_Field{0, 0, RENDER_MAX_WISPS}
TILE_CASTS     :: Tile_Field{0, 16, RENDER_MAX_WISPS}
TILE_PROJ      :: Tile_Field{1, 0, MAX_SNAPSHOT_PROJECTILES}
TILE_IMPACTS   :: Tile_Field{1, 12, MAX_CLIENT_IMPACTS}
TILE_PICKS     :: Tile_Field{1, 20, RENDER_MAX_PICKS}
TILE_BEAMS     :: Tile_Field{1, 25, MAX_SNAPSHOT_BEAMS}
TILE_HAND      :: Tile_Field{1, 29, 1}
TILE_MARK      :: Tile_Field{1, 30, 1}
TILE_MINIONS   :: Tile_Field{2, 0, MAX_SNAPSHOT_MINIONS}
TILE_CRUSHERS  :: Tile_Field{2, 14, TEAM_COUNT}
TILE_VACS      :: Tile_Field{2, 17, RENDER_MAX_VACS}
TILE_PADS      :: Tile_Field{2, 23, MAX_SNAPSHOT_PADS}
TILE_LIGHTNING :: Tile_Field{2, 27, MAX_CLIENT_STRIKES}
TILE_PYLONS    :: Tile_Field{3, 0, MAX_PYLONS}   // the rock
TILE_ORE_GLOW  :: Tile_Field{3, 7, MAX_PYLONS}   // the light in the air round it

// Fields of light_tiles, likewise.
TILE_WISP_LIGHTS    :: Tile_Field{0, 0, RENDER_MAX_WISPS}
TILE_CAST_LIGHTS    :: Tile_Field{0, 16, RENDER_MAX_WISPS}
TILE_PROJ_LIGHTS    :: Tile_Field{1, 0, MAX_SNAPSHOT_PROJECTILES}
TILE_IMPACT_LIGHTS  :: Tile_Field{1, 12, MAX_CLIENT_IMPACTS}
TILE_PYLON_LIGHTS   :: Tile_Field{1, 20, MAX_PYLONS}
TILE_BEAM_LIGHTS    :: Tile_Field{1, 27, MAX_SNAPSHOT_BEAMS}
TILE_HAND_LIGHT     :: Tile_Field{1, 31, 1}
TILE_CRUSHER_LIGHTS :: Tile_Field{2, 0, TEAM_COUNT}
TILE_PICK_LIGHTS    :: Tile_Field{2, 3, RENDER_MAX_PICKS}

// How far past its radius each kind of glow fades out.
CORONA_REACH  :: f32(3.0)   // corona
SEGMENT_REACH :: f32(2.6)   // segment_glow

// How far each light carries, in metres: the last argument of its point_light
// call at the end of the shader's main.
WISP_LIGHT_M    :: f32(10)
CAST_LIGHT_M    :: f32(8)
PYLON_LIGHT_M   :: f32(22)
CRUSHER_LIGHT_M :: f32(7)
PROJ_LIGHT_M    :: f32(7)
IMPACT_LIGHT_M  :: f32(9)
HAND_LIGHT_M    :: f32(6)
PICK_LIGHT_M    :: f32(4)
BEAM_LIGHT_M    :: f32(8)

// ---------------------------------------------------------------------------
// Bounds on the screen

Tile_Rect :: struct {
	x0, x1, y0, y1: int,
}

// Tiles a sphere can touch. Works on the tangents of the two lines that just
// touch the sphere in each axis, so it is exact at the edges of a wide view
// where a radius over depth is not.
tile_sphere :: proc(view: ^Render_View, pos: vec3, radius: f32) -> (rect: Tile_Rect, seen: bool) {
	d := pos - view.eye
	z := dot_vec3(d, view.forward)
	if z < -radius {
		return
	}
	axis :: proc(a, z, r, half: f32, tiles: int) -> (lo, hi: int, seen: bool) {
		l := math.sqrt(a * a + z * z)
		if l <= r * 1.02 {
			return 0, tiles - 1, true // the eye is inside it
		}
		mid := math.atan2(a, z)
		half_angle := math.asin(min(r / l, 1))
		LIMIT :: f32(1.55)
		if mid - half_angle > LIMIT || mid + half_angle < -LIMIT {
			return
		}
		return tile_span(math.tan(max(mid - half_angle, -LIMIT)) / half, math.tan(min(mid + half_angle, LIMIT)) / half, tiles)
	}
	sx, sy: bool
	rect.x0, rect.x1, sx = axis(dot_vec3(d, view.right), z, radius, view.half_w, TILES_X)
	rect.y0, rect.y1, sy = axis(dot_vec3(d, view.up), z, radius, view.half_h, TILES_Y)
	return rect, sx && sy
}

// The tiles from t0 to t1 along one axis of the screen, which runs from -1 to 1.
@(private = "file")
tile_span :: proc(t0, t1: f32, tiles: int) -> (lo, hi: int, seen: bool) {
	if t1 < -1 || t0 > 1 {
		return
	}
	n := f32(tiles)
	lo = clamp_int(int(math.floor((max(t0, -1) * 0.5 + 0.5) * n)), 0, tiles - 1)
	hi = clamp_int(int(math.floor((min(t1, 1) * 0.5 + 0.5) * n)), 0, tiles - 1)
	return lo, hi, true
}

// Tiles a box can touch, standing at `base` and turned by `yaw`, from its
// corner `lo` in its own frame.
@(private = "file")
tile_box :: proc(view: ^Render_View, base: vec3, yaw: f32, lo, size: vec3) -> (rect: Tile_Rect, seen: bool) {
	NEAR_M :: f32(0.05)
	s, c := math.sin(yaw), math.cos(yaw)
	x0, y0 := max(f32), max(f32)
	x1, y1 := min(f32), min(f32)
	ahead := 0
	for k in 0 ..< 8 {
		l := lo + vec3{k & 1 != 0 ? size.x : 0, k & 2 != 0 ? size.y : 0, k & 4 != 0 ? size.z : 0}
		d := base + vec3{c * l.x - s * l.y, s * l.x + c * l.y, l.z} - view.eye
		z := dot_vec3(d, view.forward)
		if z < NEAR_M {
			continue
		}
		ahead += 1
		x := dot_vec3(d, view.right) / (z * view.half_w)
		y := dot_vec3(d, view.up) / (z * view.half_h)
		x0, x1 = min(x0, x), max(x1, x)
		y0, y1 = min(y0, y), max(y1, y)
	}
	if ahead == 0 {
		return
	}
	// A box reaching past the eye has no outline to go by.
	if ahead < 8 {
		return {0, TILES_X - 1, 0, TILES_Y - 1}, true
	}
	sx, sy: bool
	rect.x0, rect.x1, sx = tile_span(x0, x1, TILES_X)
	rect.y0, rect.y1, sy = tile_span(y0, y1, TILES_Y)
	return rect, sx && sy
}

// Set bit `bit` of word `word` in every tile of the rectangle.
tile_set :: proc(tiles: ^Tile_Masks, word, bit: int, rect: Tile_Rect) {
	mask := u32(1) << u32(bit)
	for y in rect.y0 ..= rect.y1 {
		for x in rect.x0 ..= rect.x1 {
			tiles[y * TILES_X + x][word] |= mask
		}
	}
}

// ---------------------------------------------------------------------------
// Marking slot i of a field

@(private = "file")
mark_sphere :: proc(scene: ^Render_Scene, tiles: ^Tile_Masks, field: Tile_Field, i: int, pos: vec3, radius: f32) {
	if rect, seen := tile_sphere(&scene.view, pos, radius); seen {
		tile_set(tiles, field.word, field.shift + i, rect)
	}
}

// Everything within `radius` of the line from a to b, as a row of spheres that
// overlap enough to leave no gap between them.
@(private = "file")
mark_segment :: proc(scene: ^Render_Scene, tiles: ^Tile_Masks, field: Tile_Field, i: int, a, b: vec3, radius: f32) {
	SPHERES_MAX :: 48
	SPACING_MIN_M :: f32(0.25)
	length := len_vec3(b - a)
	n := clamp_int(int(math.ceil(length / max(radius, SPACING_MIN_M))), 1, SPHERES_MAX)
	half := length / f32(n) * 0.5
	for k in 0 ..< n {
		mark_sphere(scene, tiles, field, i, a + (b - a) * ((f32(k) + 0.5) / f32(n)), radius + half)
	}
}

// ---------------------------------------------------------------------------

// Twin of cast_orb_radius in shaders/scene.glsl.
@(private = "file")
cast_orb_radius :: proc(code, charge: f32) -> f32 {
	base: f32 = 0.150
	switch {
	case code < 1.5: base = 0.105
	case code < 2.5: base = 0.215
	case code < 3.5: base = 0.115
	case code < 4.5: base = 0.125
	case code < 5.5: base = 0.155
	case code < 6.5: base = 0.130
	}
	return base * (0.60 + 0.40 * charge)
}

// Fill both masks from the records. Runs once every record is packed. A slot
// with nothing in it is left unmarked.
render_tiles_build :: proc(scene: ^Render_Scene) {
	objects, lights := &scene.object_tiles, &scene.light_tiles

	for w, i in scene.wisps {
		if w.w < 0.5 {
			continue
		}
		life := w.w - math.floor(w.w)
		death_t := scene.robe_fx[i].y
		// death_swell
		filled := clampf(death_t / DEATH_SWELL_SEC, 0, 1)
		swell := 1 + filled * filled * 0.8
		face := vec3(w.xyz) + vec3{0, 0, 0.52 * (0.82 + 0.18 * life)} // wisp_glow_center
		if death_t <= DEATH_SWELL_SEC {
			mark_sphere(scene, objects, TILE_WISPS, i, w.xyz, 1.3 * swell) // robe_trace; the motes stay inside it
			mark_sphere(scene, objects, TILE_WISPS, i, face, CORONA_REACH * (0.55 + 0.15 * life) * swell)
		} else {
			mark_sphere(scene, objects, TILE_WISPS, i, face, CORONA_REACH * 2.0) // the burst at its widest
		}
		mark_sphere(scene, lights, TILE_WISP_LIGHTS, i, face, WISP_LIGHT_M)
	}

	// Cast orbs: the halo, which is wider than the orb and the lance's spike,
	// and whatever tell the spell throws ahead of it.
	for cast_orb, i in scene.wisp_cast {
		code := cast_orb.w
		if code < 0.5 {
			continue
		}
		orb := vec3(cast_orb.xyz)
		aim := vec3(scene.wisp_aim[i].xyz)
		charge := scene.wisp_aim[i].w
		r := cast_orb_radius(code, charge)
		reach := 0.6 + 2.4 * charge
		halo := r * 3.2 + charge * 0.22
		switch {
		case code < 1.5: // missile
			mark_segment(scene, objects, TILE_CASTS, i, orb, orb + aim * (reach * 0.55), SEGMENT_REACH * r * 0.9)
		case code < 2.5: // orb: the sagging lob, and a halo that swells
			prev := orb
			for k in 1 ..= 3 {
				f := f32(k) / 3
				node := orb + aim * (reach * f) - vec3{0, 0, reach * f * f * 0.55}
				mark_segment(scene, objects, TILE_CASTS, i, prev, node, SEGMENT_REACH * r * 1.1)
				prev = node
			}
			halo = max(halo, r * 5.6)
		case code < 3.5: // blink throws nothing
		case code < 4.5: // frost lance
			mark_segment(scene, objects, TILE_CASTS, i, orb, orb + aim * (reach * 1.5), SEGMENT_REACH * r * 0.75)
		case code < 5.5: // call lightning: the column, and the line to its target
			mark_segment(scene, objects, TILE_CASTS, i, orb, orb + vec3{0, 0, 1.6 + 6.0 * charge}, SEGMENT_REACH * (0.11 + 0.10 * charge))
			mark_segment(scene, objects, TILE_CASTS, i, orb, orb + aim * reach, SEGMENT_REACH * r * 0.6)
		case code < 6.5: // thunderbolt only has the halo
		case: // friendly heal
			halo = max(halo, r * 4.2)
		}
		mark_sphere(scene, objects, TILE_CASTS, i, orb, CORONA_REACH * halo)
		mark_sphere(scene, lights, TILE_CAST_LIGHTS, i, orb, CAST_LIGHT_M)
	}

	for p, i in scene.projectiles {
		if p.w < 0.5 {
			continue
		}
		type := math.floor(p.w)
		radius := p.w - type
		pos := vec3(p.xyz)
		trail: f32 = 1.8
		if type > 3.5 {
			trail = 2.6
		} else if type > 1.5 && type < 2.5 {
			trail = 0.5
		}
		tail := pos - norm_vec3(vec3(scene.proj_vel[i].xyz) + vec3{1e-4, 1e-4, 1e-4}) * trail
		mark_sphere(scene, objects, TILE_PROJ, i, pos, CORONA_REACH * radius * 3.0) // wider than any of the shapes
		mark_segment(scene, objects, TILE_PROJ, i, tail, pos, SEGMENT_REACH * radius * 1.6)
		mark_sphere(scene, lights, TILE_PROJ_LIGHTS, i, pos, PROJ_LIGHT_M)
	}

	for im, i in scene.impacts {
		if im.w < 0.5 {
			continue
		}
		type := math.floor(im.w)
		grow := 1 - (im.w - type)
		radius := 0.25 + 0.9 * grow
		if type < 1.5 {
			radius = 0.35 + 2.0 * grow
		} else if type < 2.5 {
			radius = 0.8 + 5.4 * grow
		} else if type > 4.5 && type < 5.5 {
			radius = 0.6 + 2.6 * grow
		}
		mark_sphere(scene, objects, TILE_IMPACTS, i, im.xyz, CORONA_REACH * radius)
		mark_sphere(scene, lights, TILE_IMPACT_LIGHTS, i, im.xyz, IMPACT_LIGHT_M)
	}

	for a, i in scene.pick_a {
		size := a.w
		if size < 0.01 {
			continue
		}
		wrist, neck := vec3(a.xyz), vec3(scene.pick_b[i].xyz)
		blade, heat := vec3(scene.pick_c[i].xyz), scene.pick_c[i].w
		mark_sphere(scene, objects, TILE_PICKS, i, (wrist + neck) * 0.5, 0.5 * len_vec3(neck - wrist) + 0.18 * size) // pick_trace
		mark_sphere(scene, objects, TILE_PICKS, i, neck + blade * (0.08 * size), CORONA_REACH * (0.05 + 0.07 * heat) * size)
		if heat >= 0.05 {
			mark_sphere(scene, lights, TILE_PICK_LIGHTS, i, neck + blade * (0.12 * size), PICK_LIGHT_M)
		}
	}

	for b, i in scene.beams {
		if b.w < 0.5 {
			continue
		}
		// The reach arc_glow gives ray_near: the halo of the beam itself, and
		// how far the joints of a chain, which is thinner, can stray.
		BEAM_REACH_M  :: f32(0.07 * 13.0)
		CHAIN_REACH_M :: f32(0.5 * 1.4143 + 0.04 * 2.6)
		end := vec3(scene.beam_ends[i].xyz)
		mark_segment(scene, objects, TILE_BEAMS, i, b.xyz, end, BEAM_REACH_M)
		flare := 0.13 + 0.10 * scene.beam_ends[i].w // at the top of its flicker
		mark_sphere(scene, objects, TILE_BEAMS, i, end, flare * 6.0)
		for c in 0 ..< BEAM_MAX_CHAINS {
			if chain := scene.beam_chains[i * BEAM_MAX_CHAINS + c]; chain.w >= 0.5 {
				mark_segment(scene, objects, TILE_BEAMS, i, end, chain.xyz, CHAIN_REACH_M)
			}
		}
		mark_sphere(scene, lights, TILE_BEAM_LIGHTS, i, end, BEAM_LIGHT_M)
	}

	if scene.hand_pos.w > 0.001 {
		mark_sphere(scene, objects, TILE_HAND, 0, scene.hand_pos.xyz, CORONA_REACH * 0.06 * scene.hand_pos.w)
		mark_sphere(scene, lights, TILE_HAND_LIGHT, 0, scene.hand_pos.xyz, HAND_LIGHT_M)
	}

	if scene.target_mark.w >= 0.5 {
		// target_mark_glow: out to the corners of the frame, and its stroke.
		centre := vec3(scene.target_mark.xyz)
		thick := max(0.030, len_vec3(centre - scene.view.eye) * 0.0025)
		mark_sphere(scene, objects, TILE_MARK, 0, centre, 0.62 * 1.4143 + SEGMENT_REACH * thick)
	}

	for m, i in scene.minions {
		if m.w < 0.5 {
			continue
		}
		// The middle number of minion_dims, and the sphere minion_trace asks.
		height: f32 = 1.02
		switch kind := scene.minion_fx[i].z; {
		case kind > 2.5: height = 1.78
		case kind > 1.5: height = 1.14
		}
		mark_sphere(scene, objects, TILE_MINIONS, i, vec3(m.xyz) + vec3{0, 0, height * 0.5}, height * 0.8)
	}

	for c, i in scene.crushers {
		// The sphere crusher_trace asks, which takes in the light in the hopper.
		mark_sphere(scene, objects, TILE_CRUSHERS, i, vec3(c.xyz) + vec3{0, 0, 2.3}, 4.9)
		if fx := scene.crusher_fx[i]; fx.x >= 0.05 && fx.w >= 0 {
			nip := vec3(c.xyz) + vec3{0, 0, CRUSHER_ROLL_Z + 0.25} // crusher_nip
			mark_sphere(scene, lights, TILE_CRUSHER_LIGHTS, i, nip, CRUSHER_LIGHT_M)
		}
	}

	for v, i in scene.vacs {
		if v.w < 0.01 {
			continue
		}
		// vacuum_glow: how far out the cone runs, and wider than its far end.
		mouth := vec3(v.xyz)
		mark_segment(scene, objects, TILE_VACS, i, mouth, mouth + vec3(scene.vac_dir[i].xyz) * 4.6, 2.2)
	}

	for p, i in scene.pads {
		if p.w < 0.5 {
			continue
		}
		pos := vec3(p.xyz)
		mark_segment(scene, objects, TILE_PADS, i, pos, pos + vec3{0, 0, 1.6}, SEGMENT_REACH * 0.35) // the updraft at its tallest
		mark_sphere(scene, objects, TILE_PADS, i, pos + vec3{0, 0, 0.1}, CORONA_REACH * GUST_PAD_RADIUS_M * 0.8) // wider than the rune
	}

	for l, i in scene.lightning {
		if l.w < 0.005 {
			continue
		}
		// A fresh bolt lights the whole sky, wherever the player is looking.
		if l.w > 0.8 {
			tile_set(objects, TILE_LIGHTNING.word, TILE_LIGHTNING.shift + i, {0, TILES_X - 1, 0, TILES_Y - 1})
			continue
		}
		// After that, as far as its joints and its side branch stray.
		ground := vec3(l.xyz)
		mark_segment(scene, objects, TILE_LIGHTNING, i, ground, ground + vec3{0, 0, 40}, 6.8)
	}

	for p, i in scene.pylons {
		base := vec3(p.xyz)
		bound, shape := scene.pylon_bound[i], scene.pylon_shape[i]
		if bound.x >= 0.5 {
			if rect, seen := tile_box(&scene.view, base, p.w, scene.pylon_grid_min[i].xyz, scene.pylon_grid_size[i].xyz); seen {
				tile_set(objects, TILE_PYLONS.word, TILE_PYLONS.shift + i, rect)
			}
		}
		if bound.w > 0.002 {
			mark_sphere(scene, objects, TILE_ORE_GLOW, i, base + vec3{0, 0, shape.x * 0.55}, CORONA_REACH * shape.y * 1.2)
			mark_sphere(scene, lights, TILE_PYLON_LIGHTS, i, base + vec3{0, 0, shape.x * 0.5}, PYLON_LIGHT_M)
		}
	}
}
