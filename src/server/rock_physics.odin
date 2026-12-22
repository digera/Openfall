package main

import "core:math"
import b3 "vendor:box3d"

// Loose rocks as rigid bodies.
//
// Ore_Chunk_World is still the truth about which rocks there are and what they
// are worth; this keeps one Box3D body behind each of them. Every tick it
// makes bodies for rocks that have appeared, drops the ones whose rock has
// gone, steps the world, and writes positions back. The rest of the server
// moves a rock through the procedures here and never sees a body.
//
// Only rocks live in this world. Players, minions and spells keep their own
// collision, which the client has to be able to predict; what they do to rocks
// is a push.

ROCK_DENSITY     :: f32(2.2)
ROCK_FRICTION    :: f32(0.75)
ROCK_RESTITUTION :: f32(0.12)
ROCK_SUBSTEPS    :: 4

ROCK_WALL_HALF   :: f32(0.12)   // half the thickness of the arena's walls, all of it outside
ROCK_WALL_STEP   :: f32(0.25)   // how finely an edge is searched for openings

// A body walking through rocks moves them aside at a share of its own speed.
ROCK_SHOVE_SHARE :: f32(0.75)
ROCK_SHOVE_MAX   :: f32(5.0)

Rock_Body :: struct {
	live: bool,
	id:   Ore_Chunk_ID,
	body: b3.BodyId,
	good: vec3,        // last place it was that is inside the arena
}

Rock_Tower :: struct {
	live: bool,
	mask: u64,         // which nodes the body was built from
	core: bool,
	body: b3.BodyId,
}

Rock_Physics :: struct {
	world:  b3.WorldId,
	hulls:  [ROCK_SHAPES]^b3.HullData,
	bodies: [MAX_ORE_CHUNKS]Rock_Body,
	towers: [MAX_PYLONS]Rock_Tower,
	rolls:  [TEAM_COUNT][2]b3.BodyId,

	crushers: [TEAM_COUNT]Crusher,
	shoot_cd: [MAX_ENTITIES]f32,
	refresh:  int,     // next sleeping slot to repeat in the packet
}

@(private = "file")
b3v :: #force_inline proc(v: vec3) -> b3.Vec3 {
	return {v.x, v.y, v.z}
}

@(private = "file")
b3p :: #force_inline proc(v: vec3) -> b3.Pos {
	return b3.Pos([3]f32{v.x, v.y, v.z})
}

@(private = "file")
to_b3q :: proc(q: Rock_Quat) -> b3.Quat {
	return quaternion(x = q.x, y = q.y, z = q.z, w = q.w)
}

@(private = "file")
from_b3q :: proc(q: b3.Quat) -> Rock_Quat {
	return {q.x, q.y, q.z, q.w}
}

rock_physics_init :: proc(phys: ^Rock_Physics) {
	phys^ = {}
	wd := b3.DefaultWorldDef()
	wd.gravity = {0, 0, -CHUNK_GRAVITY}
	wd.workerCount = 1
	phys.world = b3.CreateWorld(wd)

	for s in 0 ..< ROCK_SHAPES {
		pts: [ROCK_MAX_VERTS]b3.Vec3
		for v in 0 ..< rock_vert_count[s] {
			pts[v] = b3v(rock_verts[s][v])
		}
		n := i32(rock_vert_count[s])
		phys.hulls[s] = b3.CreateHull(raw_data(pts[:]), n, n)
		assert(phys.hulls[s] != nil, "a rock shape did not make a hull")
	}

	rock_build_arena(phys)
	for team in TEAMS {
		rock_build_crusher(phys, team)
		phys.crushers[team_index(team)] = Crusher{slot = -1}
	}
}

rock_physics_shutdown :: proc(phys: ^Rock_Physics) {
	b3.DestroyWorld(phys.world)
	for h in phys.hulls {
		b3.DestroyHull(h)
	}
	phys^ = {}
}

rock_physics_reset :: proc(phys: ^Rock_Physics) {
	for i in 0 ..< MAX_ORE_CHUNKS {
		rock_body_drop(phys, i)
	}
	for &c in phys.crushers {
		c = Crusher{slot = -1}
	}
	phys.shoot_cd = {}
}

// ---------------------------------------------------------------------------
// What rocks land on

@(private = "file")
rock_static_box :: proc(phys: ^Rock_Physics, at, half: vec3, q: b3.Quat, type := b3.BodyType.staticBody) -> b3.BodyId {
	bd := b3.DefaultBodyDef()
	bd.type = type
	bd.position = b3p(at)
	bd.rotation = q
	body := b3.CreateBody(phys.world, bd)
	rock_add_box(body, half, {})
	return body
}

@(private = "file")
rock_add_box :: proc(body: b3.BodyId, half, offset: vec3) {
	sd := b3.DefaultShapeDef()
	sd.baseMaterial.friction = ROCK_FRICTION
	sd.baseMaterial.restitution = ROCK_RESTITUTION
	box := b3.MakeOffsetBoxHull(half.x, half.y, half.z, b3v(offset))
	_ = b3.CreateHullShape(body, sd, &box.base)
}

@(private = "file")
yaw_quat :: proc(yaw: f32) -> b3.Quat {
	return b3.MakeQuatFromAxisAngle({0, 0, 1}, yaw)
}

// The floor, the walls round the outside of it, and the cover standing on it.
//
// The arena is a union of floor boxes, so an edge of one is only a wall where
// no other box carries on past it. Each edge is walked in short steps and the
// closed stretches become slabs standing just outside.
@(private = "file")
rock_build_arena :: proc(phys: ^Rock_Physics) {
	rock_static_box(phys, {0, 0, WORLD_FLOOR_Z - 1}, {WORLD_EXTENT + 10, WORLD_EXTENT + 10, 1}, b3.Quat_identity)

	for i in 0 ..< NUM_FLOOR_BOXES {
		b := &world_floor_boxes[i]
		for side in 0 ..< 4 {
			// Out of the box, and along the edge.
			out := side < 2 ? vec3{side == 0 ? 1 : -1, 0, 0} : vec3{0, side == 2 ? 1 : -1, 0}
			along := vec3{-out.y, out.x, 0}
			reach := side < 2 ? b.half.x : b.half.y
			length := side < 2 ? b.half.y : b.half.x

			closed_from := f32(0)
			closed := false
			n := int(math.ceil(2 * length / ROCK_WALL_STEP))
			for k in 0 ..= n {
				s := -length + 2 * length * f32(k) / f32(n)
				blocked := false
				if k < n {
					mid := s + length / f32(n)
					p := b.center + box_unrot(b, out * (reach + 0.05) + along * mid)
					p.z = WORLD_FLOOR_Z + 1
					blocked = !rock_over_floor(p)
				}
				if blocked && !closed {
					closed_from = s
					closed = true
				} else if !blocked && closed {
					closed = false
					l := out * (reach + ROCK_WALL_HALF) + along * ((closed_from + s) * 0.5)
					at := b.center + box_unrot(b, l)
					half_len := (s - closed_from) * 0.5 + 0.02
					h := vec3{ROCK_WALL_HALF, half_len, b.half.z}
					if side >= 2 {
						h = {half_len, ROCK_WALL_HALF, b.half.z}
					}
					rock_static_box(phys, at, h, yaw_quat(b.yaw))
				}
			}
		}
	}

	for i in 0 ..< NUM_COVER_BOXES {
		b := &world_solid_boxes[i]
		rock_static_box(phys, b.center, b.half, yaw_quat(b.yaw))
	}
}

// Inside the walls, whatever may be standing there.
rock_over_floor :: proc(p: vec3) -> bool {
	q := vec3{p.x, p.y, WORLD_FLOOR_Z + 1}
	for i in 0 ..< NUM_FLOOR_BOXES {
		if box_contains(&world_floor_boxes[i], q, 0) {
			return true
		}
	}
	return false
}

// The machine: a square case, four plates sloping in to the throat, and two
// rolls that really turn. Everything below the rolls is the crusher's own
// business, so there is nothing down there to land on.
@(private = "file")
rock_build_crusher :: proc(phys: ^Rock_Physics, team: Team_ID) {
	yaw := team_angle(team) + PI_F32
	q := yaw_quat(yaw)
	wall := f32(0.07)
	mid := CRUSHER_RIM_Z * 0.5

	bd := b3.DefaultBodyDef()
	bd.position = b3p(crusher_position(team))
	bd.rotation = q
	shell := b3.CreateBody(phys.world, bd)
	for s in ([2]f32{-1, 1}) {
		rock_add_box(shell, {wall, CRUSHER_HALF, mid}, {s * (CRUSHER_HALF - wall), 0, mid})
		side := (CRUSHER_RIM_Z + CRUSHER_CHEEK_H) * 0.5
		rock_add_box(shell, {CRUSHER_HALF, wall, side}, {0, s * (CRUSHER_HALF - wall), side})
	}
	// A block with its top just under the nip. The rolls turn and jostle what
	// lies on them, but nothing goes through until it is being paid for.
	plug := (CRUSHER_ROLL_Z + 0.08) * 0.5
	rock_add_box(shell, {CRUSHER_THROAT + 0.1, CRUSHER_THROAT + 0.1, plug}, {0, 0, plug})

	// Plates. Each is a slab whose top face runs from the rim down to the edge
	// of the throat.
	run := CRUSHER_HALF - CRUSHER_THROAT
	drop := CRUSHER_RIM_Z - CRUSHER_THROAT_Z
	slope := math.atan2(drop, run)
	half_len := math.sqrt(run * run + drop * drop) * 0.5
	for k in 0 ..< 4 {
		turn := f32(k) * PI_F32 * 0.5
		c := vec3{(CRUSHER_HALF + CRUSHER_THROAT) * 0.5, 0, (CRUSHER_RIM_Z + CRUSHER_THROAT_Z) * 0.5}
		n := vec3{-math.sin(slope), 0, math.cos(slope)}
		c -= n * 0.06
		at := crusher_to_world(team, {math.cos(turn) * c.x, math.sin(turn) * c.x, c.z})
		pq := b3.MulQuat(yaw_quat(yaw + turn), b3.MakeQuatFromAxisAngle({0, 1, 0}, -slope))
		rock_static_box(phys, at, {half_len, CRUSHER_HALF, 0.06}, pq)
	}

	// The ramp behind. Wider than the corner it stands in, so nothing gets past
	// the ends of it.
	{
		tilt := math.atan2(CRUSHER_RAMP_RISE, CRUSHER_RAMP_RUN)
		half := math.sqrt(CRUSHER_RAMP_RUN * CRUSHER_RAMP_RUN + CRUSHER_RAMP_RISE * CRUSHER_RAMP_RISE) * 0.5
		c := vec3{-CRUSHER_HALF - CRUSHER_RAMP_RUN * 0.5, 0, CRUSHER_RIM_Z + CRUSHER_RAMP_RISE * 0.5}
		c -= vec3{math.sin(tilt), 0, math.cos(tilt)} * 0.1
		pq := b3.MulQuat(q, b3.MakeQuatFromAxisAngle({0, 1, 0}, tilt))
		rock_static_box(phys, crusher_to_world(team, c), {half, 2.2, 0.1}, pq)
	}

	// Rolls: two crossed bars each, near enough to a toothed drum to grip.
	for s, k in ([2]f32{-1, 1}) {
		body := rock_static_box(phys, crusher_to_world(team, {s * CRUSHER_ROLL_X, 0, CRUSHER_ROLL_Z}),
			{CRUSHER_ROLL_R, CRUSHER_THROAT + 0.2, CRUSHER_ROLL_R * 0.5}, q, .kinematicBody)
		rock_add_box(body, {CRUSHER_ROLL_R * 0.5, CRUSHER_THROAT + 0.2, CRUSHER_ROLL_R}, {})
		phys.rolls[team_index(team)][k] = body
	}
}

// Turn the rolls at `spin` of full speed, inwards at the top.
rock_turn_rolls :: proc(phys: ^Rock_Physics, team: Team_ID, spin: f32) {
	axis := box_unrot(&world_solid_boxes[NUM_COVER_BOXES + team_index(team)], {0, -1, 0})
	for s, k in ([2]f32{-1, 1}) {
		b3.Body_SetAngularVelocity(phys.rolls[team_index(team)][k], b3v(axis * (-s * CRUSHER_ROLL_SPEED * spin)))
	}
}

// Towers lose and regain bumps all match. A tower's body is rebuilt when the
// set of bumps standing changes, which also wakes whatever was resting on it.
@(private = "file")
rock_sync_towers :: proc(phys: ^Rock_Physics, towers: ^Tower_World) {
	for i in 0 ..< towers.count {
		t := &towers.towers[i]
		rt := &phys.towers[i]
		mask: u64
		for n in 0 ..< t.max_count {
			if t.nodes[n].alive {
				mask |= 1 << u64(n)
			}
		}
		core := tower_core_exposed(t)
		if rt.live && rt.mask == mask && rt.core == core {
			continue
		}
		if rt.live {
			b3.DestroyBody(rt.body)
		}
		rt^ = {live = true, mask = mask, core = core}
		bd := b3.DefaultBodyDef()
		bd.position = b3p(t.base)
		rt.body = b3.CreateBody(phys.world, bd)
		sd := b3.DefaultShapeDef()
		sd.baseMaterial.friction = ROCK_FRICTION
		sd.baseMaterial.restitution = ROCK_RESTITUTION
		for n in 0 ..< t.max_count {
			if t.nodes[n].alive {
				ball := b3.Sphere{center = b3v(tower_node_world_pos(t, n) - t.base), radius = tower_node_radius(t, n)}
				_ = b3.CreateSphereShape(rt.body, sd, &ball)
			}
		}
		if core {
			bar := b3.Capsule{center1 = {0, 0, 0}, center2 = {0, 0, max(t.core_height - CORE_RADIUS, 0.1)}, radius = CORE_RADIUS}
			_ = b3.CreateCapsuleShape(rt.body, sd, &bar)
		}
	}
}

// ---------------------------------------------------------------------------
// Rocks

@(private = "file")
rock_body_drop :: proc(phys: ^Rock_Physics, i: int) {
	if phys.bodies[i].live {
		b3.DestroyBody(phys.bodies[i].body)
	}
	phys.bodies[i] = {}
}

@(private = "file")
rock_body_make :: proc(phys: ^Rock_Physics, i: int, c: ^Ore_Chunk) {
	bd := b3.DefaultBodyDef()
	bd.type = .dynamicBody
	bd.position = b3p(c.pos)
	bd.rotation = to_b3q(c.rot)
	bd.linearVelocity = b3v(c.vel)
	bd.angularVelocity = b3v(c.spin)
	bd.angularDamping = 0.6
	bd.sleepThreshold = 0.12
	body := b3.CreateBody(phys.world, bd)
	sd := b3.DefaultShapeDef()
	sd.density = ROCK_DENSITY
	sd.baseMaterial.friction = ROCK_FRICTION
	sd.baseMaterial.restitution = ROCK_RESTITUTION
	_ = b3.CreateTransformedHullShape(body, sd, phys.hulls[c.shape], b3.Transform_identity, {c.radius, c.radius, c.radius})
	phys.bodies[i] = {live = true, id = c.id, body = body, good = c.pos}
}

// Change how a rock is moving. Wakes it.
rock_set_velocity :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World, i: int, vel: vec3) {
	chunks.chunks[i].vel = vel
	if phys.bodies[i].live {
		b3.Body_SetAwake(phys.bodies[i].body, true)
		b3.Body_SetLinearVelocity(phys.bodies[i].body, b3v(vel))
	}
}

// Everything that moves a rock, then the step, then where they all ended up.
rock_physics_tick :: proc(
	phys:   ^Rock_Physics,
	chunks: ^Ore_Chunk_World,
	towers: ^Tower_World,
	world:  ^Entity_World,
	dt:     f32,
) {
	rock_sync_towers(phys, towers)

	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[i]
		if c.active && !c.in_hopper && !c.held {
			c.age += dt
			if c.age >= CHUNK_LIFETIME {
				ore_chunk_consume(chunks, i)
			}
		}
		b := &phys.bodies[i]
		// Gone, replaced, or taken over by the rolls.
		if b.live && (!c.active || c.held || b.id != c.id) {
			rock_body_drop(phys, i)
		}
		if c.active && !c.held && !b.live {
			rock_body_make(phys, i, c)
		}
	}

	rock_apply_blasts(phys, chunks)
	rock_apply_shoves(phys, chunks, world)

	b3.World_Step(phys.world, dt, ROCK_SUBSTEPS)

	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[i]
		b := &phys.bodies[i]
		if !c.active {
			continue
		}
		if !b.live {
			c.still = 0 // in the rolls, always moving
			continue
		}
		if !b3.Body_IsAwake(b.body) {
			c.vel = {}
			c.still = min(c.still + 1, 60000)
			continue
		}
		c.still = 0
		p := b3.Body_GetPosition(b.body)
		v := b3.Body_GetLinearVelocity(b.body)
		c.pos = {f32(p.x), f32(p.y), f32(p.z)}
		c.vel = {v.x, v.y, v.z}
		c.rot = from_b3q(b3.Body_GetRotation(b.body))

		// Whatever squeezed it out through a wall or the floor, a rock outside
		// the arena is ore nobody can ever have. Put it back where it was.
		if c.pos.z < WORLD_FLOOR_Z - 0.2 || !rock_over_floor(c.pos) || c.pos.z > WORLD_CEIL_Z + 20 {
			if !rock_over_floor(b.good) {
				ore_chunk_consume(chunks, i)
				rock_body_drop(phys, i)
				continue
			}
			c.pos = b.good + vec3{0, 0, 0.1}
			c.vel = {}
			b3.Body_SetTransform(b.body, b3p(c.pos), to_b3q(c.rot))
			b3.Body_SetLinearVelocity(b.body, {})
		} else {
			b.good = c.pos
		}
	}
}

@(private = "file")
rock_apply_blasts :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World) {
	for k in 0 ..< chunks.blast_count {
		bl := &chunks.blasts[k]
		for i in 0 ..< MAX_ORE_CHUNKS {
			c := &chunks.chunks[i]
			if !c.active || c.held || c.in_hopper {
				continue
			}
			d := c.pos - bl.at
			l := len_vec3(d)
			if l > bl.radius + c.radius {
				continue
			}
			away := l > 0.05 ? d / l : vec3{0, 0, 1}
			// Lifted as well as thrown: a rock pushed flat along the floor
			// digs in and stops.
			away = norm_vec3(away + vec3{0, 0, 0.6})
			falloff := 1 - 0.7 * saturate(l / bl.radius)
			rock_set_velocity(phys, chunks, i, c.vel + away * (bl.speed * falloff))
		}
	}
	chunks.blast_count = 0
}

// Feet through a pile. Not a collision: a rock never stops a body, it only
// gets out of the way of one.
@(private = "file")
rock_apply_shoves :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World, world: ^Entity_World) {
	if chunks.count == 0 {
		return
	}
	for e in 1 ..< MAX_ENTITIES {
		if !entity_alive(world, Entity_ID(e)) {
			continue
		}
		pos := world.characters[e].pos
		vel := world.characters[e].vel
		speed := math.sqrt(vel.x * vel.x + vel.y * vel.y)
		if speed < 0.5 {
			continue
		}
		push := min(speed * ROCK_SHOVE_SHARE, ROCK_SHOVE_MAX)
		for i in 0 ..< MAX_ORE_CHUNKS {
			c := &chunks.chunks[i]
			if !c.active || c.held || c.in_hopper {
				continue
			}
			d := vec3{c.pos.x - pos.x, c.pos.y - pos.y, 0}
			reach := CHARACTER_RADIUS_M + c.radius
			l2 := len2_vec3(d)
			if l2 > reach * reach || c.pos.z < pos.z - 0.2 || c.pos.z > pos.z + CHARACTER_HEIGHT_M {
				continue
			}
			l := math.sqrt(l2)
			away := l > 0.05 ? d / l : vec3{vel.x, vel.y, 0} / speed
			have := dot_vec3(c.vel, away)
			if have < push {
				rock_set_velocity(phys, chunks, i, c.vel + away * (push - have))
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Telling everyone

// Ticks a rock goes on being described after it stops: a dozen packets, so a
// client has to lose every one of them to be left with a rock in mid-air.
ROCK_SETTLE_TICKS   :: 24
ROCK_REFRESH_ASLEEP :: 8

rock_build_packet :: proc(phys: ^Rock_Physics, chunks: ^Ore_Chunk_World, tick: u32) -> (packet: Server_Rocks_Packet) {
	packet.tick_id = tick
	add :: proc(packet: ^Server_Rocks_Packet, c: ^Ore_Chunk, slot: int) {
		// Rocks about to sink away shrink first, so it reads as going.
		r := c.radius * saturate((CHUNK_LIFETIME - c.age) / CHUNK_FADE + 0.15)
		packet.rocks[packet.count] = {
			slot = u8(slot), gen = u8(c.id & 0xFF), ore = c.ore, shape = c.shape,
			held = c.held, radius = r, pos = c.pos, rot = c.rot,
		}
		packet.count += 1
	}
	asleep: [MAX_ORE_CHUNKS]bool
	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &chunks.chunks[i]
		if !c.active {
			continue
		}
		packet.present[i / 8] |= u8(1) << u8(i % 8)
		if c.still < ROCK_SETTLE_TICKS || c.age > CHUNK_LIFETIME - CHUNK_FADE {
			add(&packet, c, i)
		} else {
			asleep[i] = true
		}
	}
	sent := 0
	for k in 0 ..< MAX_ORE_CHUNKS {
		i := (phys.refresh + k) % MAX_ORE_CHUNKS
		if !asleep[i] {
			continue
		}
		add(&packet, &chunks.chunks[i], i)
		sent += 1
		if sent >= ROCK_REFRESH_ASLEEP {
			phys.refresh = (i + 1) % MAX_ORE_CHUNKS
			break
		}
	}
	return
}
