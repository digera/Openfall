package main

import "core:math"

// Rocks, crushers and vacuums, packed for the shader.
//
// There can be a hundred rocks on screen and the shader traces every ray
// against whatever it is given, so the work here is making sure a ray is given
// very little. The screen is cut into tiles and each tile gets a bit per rock
// that could cover any of it; a pixel only tests the rocks in its own tile,
// and most tiles have none.

RENDER_MAX_ROCKS   :: 128
// Loose rocks get first call on the slots, but never all of them: how loaded
// the people around you are has to stay visible over a heap.
RENDER_LOOSE_ROCKS :: 88
RENDER_MAX_VACS    :: 6
RENDER_PACK_BODIES :: 5

// Twins of ROCK_TILES_* in shaders/scene.glsl.
ROCK_TILES_X :: 32
ROCK_TILES_Y :: 18

// How big the rocks in a pack are drawn, and where the ball of them is held.
PACK_ROCK_R        :: f32(0.095)
PACK_ROCK_R_OWN    :: f32(0.042)

Rock_Packer :: struct {
	scene: ^Render_Scene,
	count: int,
}

@(private = "file")
rock_pack :: proc(rp: ^Rock_Packer, pos: vec3, radius: f32, rot: Rock_Quat, ore: Ore_Kind, shape: int, seed, glow: f32) {
	if rp.count >= RENDER_MAX_ROCKS || radius < 0.005 {
		return
	}
	x0, x1, y0, y1, seen := rock_screen_bounds(&rp.scene.view, pos, radius)
	if !seen {
		return
	}
	i := rp.count
	rp.count += 1
	rp.scene.rocks[i] = {pos.x, pos.y, pos.z, radius}
	rp.scene.rock_rot[i] = vec4(rot)
	rp.scene.rock_fx[i] = {f32(u8(ore)), f32(shape), seed, glow}
	word, bit := i / 32, u32(1) << u32(i % 32)
	for y in y0 ..= y1 {
		for x in x0 ..= x1 {
			rp.scene.rock_tiles[y * ROCK_TILES_X + x][word] |= bit
		}
	}
}

// Tiles a sphere can touch. Works on the tangents of the two lines that just
// touch the sphere in each axis, so it is exact at the edges of a wide view
// where a radius over depth is not.
@(private = "file")
rock_screen_bounds :: proc(view: ^Render_View, pos: vec3, radius: f32) -> (x0, x1, y0, y1: int, seen: bool) {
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
		t0 := math.tan(max(mid - half_angle, -LIMIT)) / half
		t1 := math.tan(min(mid + half_angle, LIMIT)) / half
		if t1 < -1 || t0 > 1 {
			return
		}
		n := f32(tiles)
		lo = clamp_int(int(math.floor((max(t0, -1) * 0.5 + 0.5) * n)), 0, tiles - 1)
		hi = clamp_int(int(math.floor((min(t1, 1) * 0.5 + 0.5) * n)), 0, tiles - 1)
		return lo, hi, true
	}
	sx, sy: bool
	x0, x1, sx = axis(dot_vec3(d, view.right), z, radius, view.half_w, ROCK_TILES_X)
	y0, y1, sy = axis(dot_vec3(d, view.up), z, radius, view.half_h, ROCK_TILES_Y)
	return x0, x1, y0, y1, sx && sy
}

// A pack as a ball of small rocks, turning slowly. `unit` is how big one is.
@(private = "file")
rock_pack_ball :: proc(rp: ^Rock_Packer, carry: [ORE_COUNT]f32, at: vec3, unit, t, stir: f32, seed: u32) {
	turn := rock_quat_mul(rock_quat_axis({0, 0, 1}, t * (0.5 + stir * 5)), rock_quat_axis({0.6, 0.8, 0}, 0.5 + math.sin(t * 0.7) * 0.2))
	slot := 0
	for k in 0 ..< ORE_COUNT {
		for _ in 0 ..< pack_rock_count(carry[k]) {
			if slot >= PACK_ROCKS_MAX {
				return
			}
			h := hash_u32(seed * 131 + u32(slot) * 7919)
			off := rock_quat_rotate(turn, pack_rock_offset(slot)) * unit
			// Each jostles on its own while more are coming in.
			off *= 1 + stir * 0.12 * math.sin(t * 31 + f32(slot) * 2.1)
			rot := rock_quat_mul(turn, rock_quat_norm({f32(h & 255) - 127, f32((h >> 8) & 255) - 127, f32((h >> 16) & 255) - 127, 60}))
			rock_pack(rp, at + off, unit, rot, ore_from_index(k), int(h >> 28) % ROCK_SHAPES, f32(h >> 24) / 256, 0.25)
			slot += 1
		}
	}
}

// Everything in this file, for one frame. Runs last, once the view and the
// wisps are settled.
render_rocks_build :: proc(scene: ^Render_Scene, sb: ^Scene_Builder, gc: ^Game_Client, playing: bool, dt: f32) {
	world := &gc.client_world
	view := &scene.view
	scene.view_right = {view.right.x, view.right.y, view.right.z, 1 / view.half_w}
	scene.view_up = {view.up.x, view.up.y, view.up.z, 1 / view.half_h}
	for s in 0 ..< ROCK_SHAPES {
		for a in 0 ..< ROCK_AXES {
			scene.rock_slabs[s * ROCK_AXES + a] = {rock_slabs[s][a][0], rock_slabs[s][a][1], 0, 0}
		}
	}
	rp := Rock_Packer{scene = scene}

	// --- Crushers ------------------------------------------------------------
	for team in TEAMS {
		ti := team_index(team)
		spin := world.have_game_state ? f32(world.game_state.crusher_spin[ti]) / 255 : 0
		// The packet says how fast ten times a second. Ease to it, and keep our
		// own count of how far round they have come.
		sb.crusher_spin[ti] += (spin - sb.crusher_spin[ti]) * min(dt * 8, 1)
		sb.crusher_turn[ti] = wrap_angle(sb.crusher_turn[ti] + CRUSHER_ROLL_SPEED * sb.crusher_spin[ti] * dt)
		at := crusher_position(team)
		scene.crushers[ti] = {at.x, at.y, at.z, wrap_angle(team_angle(team) + PI_F32)}
		scene.crusher_fx[ti] = {sb.crusher_spin[ti], sb.crusher_turn[ti], f32(u8(team)), -1}
	}

	// --- Loose rocks, nearest first ------------------------------------------
	idx:  [MAX_ORE_CHUNKS]int
	dist: [MAX_ORE_CHUNKS]f32
	n := 0
	for i in 0 ..< MAX_ORE_CHUNKS {
		r := &world.rocks.slots[i]
		if !r.visible {
			continue
		}
		if r.held {
			for team in TEAMS {
				if crusher_in_hopper(team, r.pos) {
					scene.crusher_fx[team_index(team)].w = f32(u8(r.ore))
				}
			}
		}
		// Insertion sort: there are at most ninety-six and they are nearly in
		// the same order as last frame's slots.
		d := len2_vec3(r.pos - view.eye)
		k := n
		for k > 0 && dist[k - 1] > d {
			dist[k], idx[k] = dist[k - 1], idx[k - 1]
			k -= 1
		}
		dist[k], idx[k] = d, i
		n += 1
	}
	for k in 0 ..< n {
		if rp.count >= RENDER_LOOSE_ROCKS {
			break
		}
		r := &world.rocks.slots[idx[k]]
		// Moving rock runs a little hotter, so a shot is easy to follow.
		glow := saturate(r.speed / 14)
		if r.held {
			glow = 1
		}
		rock_pack(&rp, r.pos, r.radius, r.rot, r.ore, int(r.shape) % ROCK_SHAPES, f32(r.gen) / 256, glow)
	}

	// --- Packs and vacuums -----------------------------------------------------
	nvac := 0
	vac_add :: proc(scene: ^Render_Scene, n: ^int, mouth, dir: vec3, team: Team_ID, strength: f32) {
		if n^ >= RENDER_MAX_VACS || strength < 0.02 {
			return
		}
		scene.vacs[n^] = {mouth.x, mouth.y, mouth.z, strength}
		scene.vac_dir[n^] = {dir.x, dir.y, dir.z, f32(u8(team))}
		n^ += 1
	}

	local := int(world.local_entity_id)
	pred := &world.prediction
	if playing && !pred.predicted_char.dead {
		on := vacuum_running(gc.move_input, gc.charging_spell, false)
		sb.vac_blend[local] = approach(sb.vac_blend[local], on ? 1 : 0, dt * 6)
		blend := sb.vac_blend[local]
		// Low and to the left: the pick and the cast orb have the right hand.
		// Vacuuming or shooting brings it to the middle, over the mouth.
		centre := max(blend, world.shot_pulse)
		at := view.eye + view.forward * (0.60 - 0.05 * world.haul_pulse) +
			view.right * lerpf(-0.27, 0, centre) + view.up * lerpf(-0.27, -0.31, centre)
		unit := PACK_ROCK_R_OWN * (1 + 0.18 * world.haul_pulse * world.haul_pulse)
		rock_pack_ball(&rp, pred.predicted_char.carrying_ore, at, unit, sb.world_t, blend, 1)
		vac_add(scene, &nvac, view.eye + view.forward * 0.5 - view.up * 0.24, view.forward, world.local_team, blend)
	}

	order: [MAX_ENTITIES]int
	od:    [MAX_ENTITIES]f32
	m := 0
	for i in 1 ..< MAX_ENTITIES {
		remote := &world.remote_entities[i]
		if i == local && playing {
			continue
		}
		on := remote.active && remote.count > 0 && !remote.display_state.dead
		sb.vac_blend[i] = approach(sb.vac_blend[i], on && remote.vacuuming ? 1 : 0, dt * 6)
		if !on || (carry_total(remote.carrying_ore) < 0.5 && sb.vac_blend[i] < 0.02) {
			continue
		}
		d := len2_vec3(remote.display_state.pos - view.eye)
		k := m
		for k > 0 && od[k - 1] > d {
			od[k], order[k] = od[k - 1], order[k - 1]
			k -= 1
		}
		od[k], order[k] = d, i
		m += 1
	}
	for k in 0 ..< min(m, RENDER_PACK_BODIES) {
		i := order[k]
		remote := &world.remote_entities[i]
		fwd := camera_forward(remote.display_state.yaw, remote.display_state.pitch)
		flat := camera_forward(remote.display_state.yaw, 0)
		eye := remote.display_state.pos + vec3{0, 0, character_eye_height(remote.display_state)}
		// Clear of the robe's front.
		at := eye + flat * 0.58 - vec3{0, 0, 0.42}
		rock_pack_ball(&rp, remote.carrying_ore, at, PACK_ROCK_R, sb.world_t + f32(i), sb.vac_blend[i], u32(i))
		vac_add(scene, &nvac, at + flat * 0.1, fwd, remote.team, sb.vac_blend[i])
	}
}

@(private = "file")
approach :: proc(v, to, step: f32) -> f32 {
	return v < to ? min(v + step, to) : max(v - step, to)
}
