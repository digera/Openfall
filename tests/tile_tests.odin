package main

// Screen tiles against what the scene shader draws, with no window and no GPU:
// run_tiles.ps1 / run_tiles.sh stage this with src/*.odin and src/client/*.odin
// in place of a platform backend, so platform_run is where the tests start.
//
// Scenes are filled at random. Then for everything in them, points are taken
// out to the edge of what scene.glsl draws or lights there, and the tile each
// one shows in has to be marked. The reaches are written out again here, from
// the shader, rather than taken from the code under test, and the lines they
// come from are looked for in scene.glsl, so one that changes there is noticed.

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:strconv"
import "core:strings"

SCENES           :: 600
POINTS_PER_SHAPE :: 40

SCENE_GLSL := #load("scene.glsl", string)

// --- The platform's half of the contract, with nothing behind it ------------

Client_Renderer :: struct {}
client_renderer_init     :: proc(r: ^Client_Renderer) {}
client_renderer_shutdown :: proc(r: ^Client_Renderer) {}
client_renderer_draw     :: proc(r: ^Client_Renderer, gc: ^Game_Client) {}
platform_frame_duration  :: proc() -> f64 { return 1.0 / 60 }
platform_mouse_locked    :: proc() -> bool { return false }
platform_lock_mouse      :: proc(lock: bool) {}

@(private = "file") failures: int

@(private = "file")
expect :: proc(ok: bool, what: string, args: ..any) {
	if !ok { failures += 1 }
	fmt.printf("  %s %s", ok ? "ok  " : "FAIL", what)
	if len(args) > 0 { fmt.print("  "); fmt.print(..args) }
	fmt.println()
}

// --- Fields -----------------------------------------------------------------

@(private = "file")
Named_Field :: struct {
	name:   string,
	field:  Tile_Field,
	lights: bool,
	tested, missed: int,
}

@(private = "file")
fields := [?]Named_Field{
	{name = "TILE_WISPS", field = TILE_WISPS},
	{name = "TILE_CASTS", field = TILE_CASTS},
	{name = "TILE_PROJ", field = TILE_PROJ},
	{name = "TILE_IMPACTS", field = TILE_IMPACTS},
	{name = "TILE_PICKS", field = TILE_PICKS},
	{name = "TILE_BEAMS", field = TILE_BEAMS},
	{name = "TILE_HAND", field = TILE_HAND},
	{name = "TILE_MARK", field = TILE_MARK},
	{name = "TILE_MINIONS", field = TILE_MINIONS},
	{name = "TILE_CRUSHERS", field = TILE_CRUSHERS},
	{name = "TILE_VACS", field = TILE_VACS},
	{name = "TILE_PADS", field = TILE_PADS},
	{name = "TILE_LIGHTNING", field = TILE_LIGHTNING},
	{name = "TILE_PYLONS", field = TILE_PYLONS},
	{name = "TILE_ORE_GLOW", field = TILE_ORE_GLOW},
	{name = "TILE_WISP_LIGHTS", field = TILE_WISP_LIGHTS, lights = true},
	{name = "TILE_CAST_LIGHTS", field = TILE_CAST_LIGHTS, lights = true},
	{name = "TILE_PROJ_LIGHTS", field = TILE_PROJ_LIGHTS, lights = true},
	{name = "TILE_IMPACT_LIGHTS", field = TILE_IMPACT_LIGHTS, lights = true},
	{name = "TILE_PYLON_LIGHTS", field = TILE_PYLON_LIGHTS, lights = true},
	{name = "TILE_BEAM_LIGHTS", field = TILE_BEAM_LIGHTS, lights = true},
	{name = "TILE_HAND_LIGHT", field = TILE_HAND_LIGHT, lights = true},
	{name = "TILE_CRUSHER_LIGHTS", field = TILE_CRUSHER_LIGHTS, lights = true},
	{name = "TILE_PICK_LIGHTS", field = TILE_PICK_LIGHTS, lights = true},
}

// The shader's own copy of a field: `const ivec3 NAME = ivec3(word, bit, count);`
@(private = "file")
shader_field :: proc(name: string) -> (f: Tile_Field, ok: bool) {
	for line in strings.split_lines(SCENE_GLSL, context.temp_allocator) {
		words := strings.fields(line, context.temp_allocator)
		if len(words) < 7 || words[0] != "const" || words[1] != "ivec3" || words[2] != name {
			continue
		}
		word := strconv.parse_int(strings.trim_suffix(strings.trim_prefix(words[4], "ivec3("), ",")) or_return
		shift := strconv.parse_int(strings.trim(words[5], ",")) or_return
		count := strconv.parse_int(strings.trim(words[6], ");")) or_return
		return {word, shift, count}, true
	}
	return
}

@(private = "file")
test_fields :: proc() {
	taken: [2][4]u32
	apart := true
	for f in fields {
		twin, found := shader_field(f.name)
		if !found || twin != f.field {
			expect(false, f.name, "here", f.field, "in scene.glsl", twin)
		}
		bits := u32((u64(1) << u32(f.field.count)) - 1) << u32(f.field.shift)
		apart &&= f.field.shift + f.field.count <= 32 && taken[int(f.lights)][f.field.word] & bits == 0
		taken[int(f.lights)][f.field.word] |= bits
	}
	expect(apart, "no two fields share a bit")
}

// Where check_scene has its numbers from: how far each thing in scene.glsl is
// drawn or lights. A line that is not there any more was changed, and then its
// reach in render_tiles.odin and in check_scene has to be looked at again.
@(private = "file")
SHADER_REACHES := [?]string{
	"if (d2 >= radius * radius * 9.0) return 0.0;",    // corona
	"if (d2 >= radius * radius * 6.76) return 0.0;",   // segment_glow
	"const float DEATH_SWELL     = 1.8;",
	"const float PAD_RADIUS = 0.9;",
	"0.5 * length(nk - wr) + 0.18 * s, t)",
	"bounds_hit(ro, rd, crushers[i].xyz + vec3(0.0, 0.0, 2.3), 4.9, t0)",
	"const float REACH = 4.6;",
	"ray_near(ro, rd, at, at + dir * REACH, 2.2)",
	"bounds_hit(ro, rd, c, dim.y * 0.8, t)",
	"bounds_hit(ro, rd, c, 1.3 * scale * swell, t)",
	"const float span = 0.62;",
	"float thick = max(0.030, dist * 0.0025);",
	"wisp_glow_center(w), 0.8 + 1.2 * pop)",
	"corona(ro, rd, glow_tmax, c, (0.55 + 0.15 * hpv) * death_swell(death_t))",
	"float reach = 0.6 + 2.4 * charge;",
	"corona(ro, rd, glow_tmax, orb, r * 3.2 + charge * 0.22)",
	"orb + aim * (reach * 0.55), r * 0.9)",
	"segment_glow(ro, rd, glow_tmax, prev, node, r * 1.1)",
	"corona(ro, rd, glow_tmax, orb, r * (4.2 + 1.4 * sin(t * 3.2)))",
	"orb + aim * (reach * 1.5), r * 0.75)",
	"vec3 top = orb + vec3(0.0, 0.0, 1.6 + 6.0 * charge);",
	"segment_glow(ro, rd, glow_tmax, orb, top, 0.11 + 0.10 * charge)",
	"orb + aim * reach, r * 0.6)",
	"corona(ro, rd, glow_tmax, orb, r * 4.2)",
	"corona(ro, rd, glow_tmax, p.xyz, radius * 3.0)",
	"? 0.5 : ((ptype > 3.5) ? 2.6 : 1.8);",
	"segment_glow(ro, rd, glow_tmax, tail, p.xyz, radius * 1.6)",
	"float rad = 0.25 + 0.9 * grow;",
	"rad = 0.8 + 5.4 * grow;",
	"rad = 0.35 + 2.0 * grow;",
	"rad = 0.6 + 2.6 * grow;",
	"float rise = 1.3 + 0.3 * sin(",
	"pd.xyz + vec3(0.0, 0.0, rise), 0.35)",
	"pd.xyz + vec3(0.0, 0.0, 0.1), PAD_RADIUS * 0.8)",
	"corona(ro, rd, glow_tmax, hand_pos.xyz, 0.06 * hand_pos.w)",
	"corona(ro, rd, glow_tmax, head, (0.05 + 0.07 * heat) * s)",
	"corona(ro, rd, glow_tmax, c, pylon_shape[i].y * 1.2)",
	"corona(ro, rd, glow_tmax + 0.4, crusher_nip(i), 0.45)",
	"ray_near(ro, rd, top, ground, 6.8)",
	"float spike = smoothstep(0.8, 1.0, life);",
	"arc_glow(ro, rd, glow_tmax, B.xyz, E.xyz, 0.07, 0.35, float(i))",
	"arc_glow(ro, rd, glow_tmax, E.xyz, C.xyz, 0.04, 0.5,",
	"segment_glow(ro, rd, tmax, a, b, radius * 5.0)",
	"float flare = 0.10 + 0.10 * E.w + 0.03 * sin(",
	"smoothstep(flare, flare * 6.0, d_end)",
	"(2.4 + 1.2 * hpv) * lit, 10.0);",             // from here the lights
	"0.8 + 3.2 * wisp_aim[i].w, 8.0);",
	"9.0 * standing, 22.0);",
	"4.5 * spin * flick, 7.0);",
	"spell_tint(floor(p.w)), 2.2, 7.0);",
	"9.0 * age * age, 9.0);",
	"0.9 + 1.4 * fx.w + 0.6 * hand_cast.y, 6.0);",
	"3.0 * heat, 4.0);",
	"6.0 * flicker, 8.0);",
}

@(private = "file")
test_shader_reaches :: proc() {
	same := true
	for line in SHADER_REACHES {
		if !strings.contains(SCENE_GLSL, line) {
			same = false
			expect(false, "no longer in scene.glsl, so check its reach:", line)
		}
	}
	expect(same, "the shader still draws as far as the bounds were made for")
}

// --- Points -----------------------------------------------------------------

@(private = "file")
between :: proc(lo, hi: f32) -> f32 {
	return rand.float32_range(lo, hi)
}

@(private = "file")
direction :: proc() -> vec3 {
	z := between(-1, 1)
	a := between(-math.PI, math.PI)
	r := math.sqrt(1 - z * z)
	return {r * math.cos(a), r * math.sin(a), z}
}

@(private = "file")
check_point :: proc(scene: ^Render_Scene, f: ^Named_Field, i: int, p: vec3) {
	// Where the shader finds this point's pixel, and so its tile.
	view := &scene.view
	d := p - view.eye
	z := dot_vec3(d, view.forward)
	if z < 1e-3 {
		return
	}
	x := dot_vec3(d, view.right) / (z * view.half_w) * 0.5 + 0.5
	y := dot_vec3(d, view.up) / (z * view.half_h) * 0.5 + 0.5
	// A hair inside each edge, where rounding would pick the tile.
	EDGE :: f32(1e-4)
	tx, ty := x * TILES_X, y * TILES_Y
	if tx <= EDGE || ty <= EDGE || tx >= TILES_X - EDGE || ty >= TILES_Y - EDGE ||
	   abs(tx - math.round(tx)) < EDGE || abs(ty - math.round(ty)) < EDGE {
		return
	}
	tiles := f.lights ? &scene.light_tiles : &scene.object_tiles
	f.tested += 1
	if tiles[int(ty) * TILES_X + int(tx)][f.field.word] & (u32(1) << u32(f.field.shift + i)) == 0 {
		f.missed += 1
	}
}

@(private = "file")
named :: proc(name: string) -> ^Named_Field {
	for &f in fields {
		if f.name == name { return &f }
	}
	panic("no such field")
}

// Points out to `reach` of the line from a to b. Half of them are where a ray
// from the eye only just touches: the outline is what a bound can cut into.
@(private = "file")
check_line :: proc(scene: ^Render_Scene, name: string, i: int, a, b: vec3, reach: f32) {
	f := named(name)
	r := reach * 0.999
	for k in 0 ..< POINTS_PER_SHAPE {
		on := a + (b - a) * between(0, 1)
		to_eye := scene.view.eye - on
		dist := len_vec3(to_eye)
		if k % 2 == 0 || dist <= r {
			check_point(scene, f, i, on + direction() * (r * math.sqrt(between(0, 1))))
			continue
		}
		towards := to_eye / dist
		side := norm_vec3(cross_vec3(towards, direction()))
		lean := r / dist
		check_point(scene, f, i, on + towards * (r * lean) + side * (r * math.sqrt(1 - lean * lean)))
	}
}

@(private = "file")
check_ball :: proc(scene: ^Render_Scene, name: string, i: int, c: vec3, reach: f32) {
	check_line(scene, name, i, c, c, reach)
}

// --- A scene ------------------------------------------------------------------

// Somewhere about the view: mostly ahead of it, near as often as far.
@(private = "file")
place :: proc(view: ^Render_View) -> vec3 {
	d := between(0, 1)
	d = 0.3 + d * d * 60
	return view.eye + view.forward * (d * between(-0.4, 1)) + view.right * (d * between(-1.2, 1.2)) + view.up * (d * between(-0.7, 0.7))
}

@(private = "file")
random_scene :: proc(scene: ^Render_Scene) {
	scene^ = {}
	right, up, forward := camera_view_basis(between(-math.PI, math.PI), between(-1.4, 1.4), between(-0.2, 0.2))
	view := &scene.view
	view^ = {eye = {between(-60, 60), between(-60, 60), between(0.5, 8)}, right = right, up = up, forward = forward}
	view.half_h = math.tan(between(60, 95) * math.PI / 360)
	view.half_w = view.half_h * between(0.6, 2.4)

	with :: proc(p: vec3, w: f32) -> vec4 { return {p.x, p.y, p.z, w} }
	kind :: proc(lo, hi: int) -> f32 { return f32(lo + rand.int_max(hi - lo + 1)) }

	for i in 0 ..< RENDER_MAX_WISPS {
		scene.wisps[i] = with(place(view), kind(1, 3) + between(0.05, 0.95))
		scene.robe_fx[i].y = between(0, 1) < 0.5 ? 0 : between(0, DEATH_ANIM_SEC)
		scene.wisp_cast[i] = with(place(view), kind(1, 7))
		scene.wisp_aim[i] = with(direction(), between(0.01, 1))
	}
	for i in 0 ..< len(scene.projectiles) {
		scene.projectiles[i] = with(place(view), kind(1, 4) + between(0.05, 0.95))
		scene.proj_vel[i] = with(direction() * between(0, 50), 0)
	}
	for &im in scene.impacts { im = with(place(view), kind(1, 7) + between(0.01, 0.99)) }
	for i in 0 ..< len(scene.pick_a) {
		wrist := place(view)
		size := between(0.02, 1)
		scene.pick_a[i] = with(wrist, size)
		scene.pick_b[i] = with(wrist + direction() * (0.6 * size), 1)
		scene.pick_c[i] = with(direction(), between(0, 1))
	}
	for i in 0 ..< len(scene.beams) {
		scene.beams[i] = with(place(view), kind(6, 7))
		scene.beam_ends[i] = with(place(view), kind(0, 1))
		for c in 0 ..< BEAM_MAX_CHAINS { scene.beam_chains[i * BEAM_MAX_CHAINS + c] = with(place(view), kind(0, 1)) }
	}
	scene.hand_pos = with(view.eye + forward * 0.62 + right * 0.27 - up * 0.25, between(1, 2.3))
	scene.target_mark = with(place(view), kind(1, 2))
	for i in 0 ..< len(scene.minions) {
		scene.minions[i] = with(place(view), kind(2, 4))
		scene.minion_fx[i].z = kind(1, 3)
	}
	for i in 0 ..< TEAM_COUNT {
		scene.crushers[i] = with(place(view), between(-math.PI, math.PI))
		scene.crusher_fx[i] = {between(0.05, 1), 0, f32(i + 1), kind(0, 3)}
	}
	for i in 0 ..< len(scene.vacs) {
		scene.vacs[i] = with(place(view), between(0.02, 1))
		scene.vac_dir[i] = with(direction(), 1)
	}
	for &p in scene.pads { p = with(place(view), kind(1, 3) + between(0.01, 0.99)) }
	for &l in scene.lightning { l = with(place(view), between(0.01, 1)) }
	for i in 0 ..< MAX_PYLONS {
		scene.pylons[i] = with(place(view), between(-math.PI, math.PI))
		scene.pylon_shape[i] = {between(1, 20), between(1, 4), 0, 1}
		scene.pylon_bound[i] = {1, 1, 3, between(0.01, 1)}
		size := vec3{between(3, 9), between(3, 9), between(2, 24)}
		scene.pylon_grid_min[i] = with(vec3{-0.5 * size.x, -0.5 * size.y, -0.5}, 0)
		scene.pylon_grid_size[i] = with(size, 0)
	}
	render_tiles_build(scene)
}

// Everything scene.glsl draws, with the radii it draws it at.
@(private = "file")
check_scene :: proc(scene: ^Render_Scene) {
	for w, i in scene.wisps {
		life := w.w - math.floor(w.w)
		scale := 0.82 + 0.18 * life
		death_t := scene.robe_fx[i].y
		face := vec3(w.xyz) + vec3{0, 0, 0.52 * scale}
		check_ball(scene, "TILE_WISP_LIGHTS", i, face, 10)
		if death_t > 0.40 {
			check_ball(scene, "TILE_WISPS", i, face, 3 * (0.8 + 1.2 * (death_t - 0.40) / 0.12))
			continue
		}
		swell := 1 + 0.8 * (death_t / 0.40) * (death_t / 0.40)
		check_ball(scene, "TILE_WISPS", i, w.xyz, 1.3 * scale * swell)
		check_ball(scene, "TILE_WISPS", i, face, 3 * (0.55 + 0.15 * life) * swell)
	}
	bases := [?]f32{0.105, 0.215, 0.115, 0.125, 0.155, 0.130, 0.150}
	for cast_orb, i in scene.wisp_cast {
		orb, aim := vec3(cast_orb.xyz), vec3(scene.wisp_aim[i].xyz)
		code, charge := int(cast_orb.w), scene.wisp_aim[i].w
		r := bases[code - 1] * (0.6 + 0.4 * charge)
		reach := 0.6 + 2.4 * charge
		check_ball(scene, "TILE_CAST_LIGHTS", i, orb, 8)
		check_ball(scene, "TILE_CASTS", i, orb, 3 * (r * 3.2 + charge * 0.22))
		switch code {
		case 1: check_line(scene, "TILE_CASTS", i, orb, orb + aim * (reach * 0.55), 2.6 * r * 0.9)
		case 2:
			check_ball(scene, "TILE_CASTS", i, orb, 3 * r * (4.2 + 1.4))
			prev := orb
			for k in 1 ..= 3 {
				f := f32(k) / 3
				node := orb + aim * (reach * f) - vec3{0, 0, reach * f * f * 0.55}
				check_line(scene, "TILE_CASTS", i, prev, node, 2.6 * r * 1.1)
				prev = node
			}
		case 4:
			check_line(scene, "TILE_CASTS", i, orb, orb + aim * (reach * 1.5), 2.6 * r * 0.75)
			check_line(scene, "TILE_CASTS", i, orb, orb + aim * (r * 1.35 * 3 * (0.4 + 0.6 * charge)), r * 0.6)
		case 5:
			check_line(scene, "TILE_CASTS", i, orb, orb + vec3{0, 0, 1.6 + 6 * charge}, 2.6 * (0.11 + 0.10 * charge))
			check_line(scene, "TILE_CASTS", i, orb, orb + aim * reach, 2.6 * r * 0.6)
		case 7: check_ball(scene, "TILE_CASTS", i, orb, 3 * r * 4.2)
		}
	}
	for p, i in scene.projectiles {
		type := int(p.w)
		radius := p.w - f32(type)
		back := norm_vec3(vec3(scene.proj_vel[i].xyz) + vec3{1e-4, 1e-4, 1e-4})
		trail: f32 = type == 2 ? 0.5 : (type == 4 ? 2.6 : 1.8)
		check_ball(scene, "TILE_PROJ_LIGHTS", i, p.xyz, 7)
		check_ball(scene, "TILE_PROJ", i, p.xyz, 3 * radius * 3)
		check_line(scene, "TILE_PROJ", i, p.xyz, vec3(p.xyz) - back * trail, 2.6 * radius * 1.6)
	}
	for im, i in scene.impacts {
		type := int(im.w)
		grow := 1 - (im.w - f32(type))
		radius: f32
		switch type {
		case 1: radius = 0.35 + 2.0 * grow
		case 2: radius = 0.8 + 5.4 * grow
		case 5: radius = 0.6 + 2.6 * grow
		case:   radius = 0.25 + 0.9 * grow
		}
		check_ball(scene, "TILE_IMPACT_LIGHTS", i, im.xyz, 9)
		check_ball(scene, "TILE_IMPACTS", i, im.xyz, 3 * radius)
	}
	for a, i in scene.pick_a {
		size, heat := a.w, scene.pick_c[i].w
		wrist, neck, blade := vec3(a.xyz), vec3(scene.pick_b[i].xyz), vec3(scene.pick_c[i].xyz)
		check_line(scene, "TILE_PICKS", i, wrist, neck, 0.011 * size)
		check_line(scene, "TILE_PICKS", i, neck - blade * (0.06 * size), neck + blade * (0.14 * size), 0.017 * size)
		check_ball(scene, "TILE_PICKS", i, neck + blade * (0.08 * size), 3 * (0.05 + 0.07 * heat) * size)
		if heat >= 0.05 { check_ball(scene, "TILE_PICK_LIGHTS", i, neck + blade * (0.12 * size), 4) }
	}
	for b, i in scene.beams {
		end, body := vec3(scene.beam_ends[i].xyz), scene.beam_ends[i].w
		check_ball(scene, "TILE_BEAM_LIGHTS", i, end, 8)
		check_line(scene, "TILE_BEAMS", i, b.xyz, end, max(2.6 * 0.07 * 5, 0.35 * math.SQRT_TWO + 2.6 * 0.07))
		check_ball(scene, "TILE_BEAMS", i, end, 6 * (0.10 + 0.10 * body + 0.03))
		for c in 0 ..< BEAM_MAX_CHAINS {
			if chain := scene.beam_chains[i * BEAM_MAX_CHAINS + c]; chain.w > 0.5 {
				check_line(scene, "TILE_BEAMS", i, end, chain.xyz, max(2.6 * 0.04 * 5, 0.5 * math.SQRT_TWO + 2.6 * 0.04))
			}
		}
	}
	check_ball(scene, "TILE_HAND", 0, scene.hand_pos.xyz, 3 * 0.06 * scene.hand_pos.w)
	check_ball(scene, "TILE_HAND_LIGHT", 0, scene.hand_pos.xyz, 6)
	{
		centre := vec3(scene.target_mark.xyz)
		thick := max(0.030, len_vec3(centre - scene.view.eye) * 0.0025)
		check_ball(scene, "TILE_MARK", 0, centre, 0.62 * math.SQRT_TWO + 2.6 * thick)
	}
	for m, i in scene.minions {
		heights := [?]f32{1.02, 1.14, 1.78}
		h := heights[int(scene.minion_fx[i].z) - 1]
		check_ball(scene, "TILE_MINIONS", i, vec3(m.xyz) + vec3{0, 0, 0.5 * h}, 0.8 * h)
	}
	for c, i in scene.crushers {
		nip := vec3(c.xyz) + vec3{0, 0, 0.95 + 0.25}
		check_ball(scene, "TILE_CRUSHER_LIGHTS", i, nip, 7)
		check_ball(scene, "TILE_CRUSHERS", i, nip, 3 * 0.45)
		check_box(scene, "TILE_CRUSHERS", i, c.xyz, c.w, {-1.45 - 1.8, -2.35, 0}, {1.45 + 0.1, 2.35, 2.0 + 2.6 + 0.1})
	}
	for v, i in scene.vacs {
		mouth := vec3(v.xyz)
		check_line(scene, "TILE_VACS", i, mouth, mouth + vec3(scene.vac_dir[i].xyz) * 4.6, 0.08 + 4.6 * 0.42)
	}
	for p, i in scene.pads {
		pos := vec3(p.xyz)
		check_line(scene, "TILE_PADS", i, pos, pos + vec3{0, 0, 1.3 + 0.3}, 2.6 * 0.35)
		check_ball(scene, "TILE_PADS", i, pos + vec3{0, 0, 0.1}, 3 * 0.9 * 0.8)
	}
	for l, i in scene.lightning {
		if l.w > 0.8 {
			// The sky blinks wherever the player is looking.
			f := named("TILE_LIGHTNING")
			for _ in 0 ..< POINTS_PER_SHAPE { check_point(scene, f, i, scene.view.eye + direction()) }
			continue
		}
		ground := vec3(l.xyz)
		check_line(scene, "TILE_LIGHTNING", i, ground, ground + vec3{0, 0, 40}, 6.8)
	}
	for p, i in scene.pylons {
		base, shape := vec3(p.xyz), scene.pylon_shape[i]
		lo := vec3(scene.pylon_grid_min[i].xyz)
		check_box(scene, "TILE_PYLONS", i, base, p.w, lo, lo + vec3(scene.pylon_grid_size[i].xyz))
		check_ball(scene, "TILE_ORE_GLOW", i, base + vec3{0, 0, shape.x * 0.55}, 3 * shape.y * 1.2)
		check_ball(scene, "TILE_PYLON_LIGHTS", i, base + vec3{0, 0, shape.x * 0.5}, 22)
	}
}

// Points on the faces of a box standing at `base`, turned by `yaw`.
@(private = "file")
check_box :: proc(scene: ^Render_Scene, name: string, i: int, base: vec3, yaw: f32, lo, hi: vec3) {
	f := named(name)
	for _ in 0 ..< POINTS_PER_SHAPE {
		l := vec3{between(lo.x, hi.x), between(lo.y, hi.y), between(lo.z, hi.z)}
		axis := rand.int_max(3)
		l[axis] = between(0, 1) < 0.5 ? lo[axis] : hi[axis]
		s, c := math.sin(yaw), math.cos(yaw)
		check_point(scene, f, i, base + vec3{c * l.x - s * l.y, s * l.x + c * l.y, l.z})
	}
}

@(private = "file")
marked_tiles :: proc(tiles: ^Tile_Masks) -> (n: int) {
	for t in tiles { if t != {} { n += 1 } }
	return
}

platform_run :: proc(title: cstring, width, height: i32) {
	rand.reset(12345)
	scene := new(Render_Scene)

	fmt.println("Masks and their twins in the shader")
	test_fields()
	test_shader_reaches()

	fmt.printfln("Everything drawn is in a marked tile, over %d random scenes", SCENES)
	for _ in 0 ..< SCENES {
		random_scene(scene)
		check_scene(scene)
	}
	for f in fields {
		expect(f.missed == 0 && f.tested > 0, f.name, f.tested, "points,", f.missed, "missed")
	}

	fmt.println("And not much more is")
	scene^ = {}
	scene.view = {right = {0, -1, 0}, up = {0, 0, 1}, forward = {1, 0, 0}, half_w = 1.44, half_h = 0.81}
	for i in 0 ..< TEAM_COUNT { scene.crushers[i].x = -100 } // behind the view
	render_tiles_build(scene)
	expect(scene.object_tiles == {} && scene.light_tiles == {}, "an empty scene marks nothing")
	scene.minions[0] = {30, 0, 0, 2}
	scene.minion_fx[0].z = 3
	render_tiles_build(scene)
	expect(marked_tiles(&scene.object_tiles) <= 4, "a heavy 30 m off marks a few tiles", marked_tiles(&scene.object_tiles))
	expect(scene.light_tiles == {}, "and lights nothing")

	if failures > 0 {
		fmt.printfln("%d FAILED", failures)
		host_exit(1)
	}
	fmt.println("All tile tests passed")
}
