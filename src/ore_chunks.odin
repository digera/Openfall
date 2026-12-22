package main

import "core:math"
import "base:runtime"

// Rocks: what comes off a tower, and the only form ore ever moves in.
//
// A rock is a rigid body. The server steps it in Box3D
// (src/server/rock_physics.odin), so it tumbles down the tower it came off,
// piles up, and gets thrown about by anything that goes off next to it. This
// file is the plain data both sides share: what a rock is, what shape it has,
// and how one is made. Nothing here knows about the physics engine, because
// the client compiles this file too and never simulates a rock.
//
// Nobody picks a rock up by walking over it. It goes into a pack through the
// vacuum (vacuum.odin) and comes out of it again at muzzle speed, and it is
// worth nothing until it has been through a crusher (crusher.odin).

// Slots, not a list: a rock keeps its slot for life and the slot number is its
// name on the wire. The presence mask in Server_Rocks_Packet is this many bits
// and the packet is sized to carry every slot at once, so raising it means
// checking ROCKS_WORST_BYTES.
MAX_ORE_CHUNKS :: 96

CHUNK_GRAVITY  :: f32(20.0)
CHUNK_LIFETIME :: f32(90.0)   // unclaimed ore sinks back into the ground
CHUNK_FADE     :: f32(3.0)    // it shrinks away over this long rather than vanishing

// What one ordinary lane rock is worth, and the most a pack will put into a
// single rock on the way out.
CHUNK_ORE_BASE :: f32(8.0)
CHUNK_ORE_SHOT :: f32(10.0)

// Radius of the sphere the rock just fits inside.
CHUNK_RADIUS_MIN :: f32(0.20)
CHUNK_RADIUS_MAX :: f32(0.48)
CHUNK_RADIUS_REF :: f32(0.32)

Ore_Chunk_ID :: u16

// x, y, z, w
Rock_Quat :: distinct [4]f32
ROCK_QUAT_IDENTITY :: Rock_Quat{0, 0, 0, 1}

Ore_Chunk :: struct {
	active: bool,
	id:     Ore_Chunk_ID,
	ore:    Ore_Kind,
	pos:    vec3,
	vel:    vec3,
	rot:    Rock_Quat,
	spin:   vec3,
	radius: f32,
	shape:  u8,    // which of ROCK_SHAPES it was cut to
	amount: f32,   // ore it is worth
	age:    f32,

	// Inside a crusher's hopper: spoken for, so no vacuum can have it back and
	// it does not time out while it waits its turn.
	in_hopper: bool,
	// Between the rolls. The crusher moves it from here, not the physics.
	held:      bool,
	// Ticks since the physics last moved it. The packet stops repeating a rock
	// once everyone has had several chances to hear where it stopped.
	still:     u16,
}

Ore_Chunk_World :: struct {
	chunks:  [MAX_ORE_CHUNKS]Ore_Chunk,
	count:   int,
	next_id: Ore_Chunk_ID,

	// Blasts since the last physics step. Spells go off in code that has never
	// heard of a rock, so they leave a note here and the physics reads it.
	blasts:      [MAX_ROCK_BLASTS]Rock_Blast,
	blast_count: int,
}

MAX_ROCK_BLASTS :: 24

Rock_Blast :: struct {
	at:     vec3,
	radius: f32,
	speed:  f32,   // m/s given to a rock at the centre
}

// The one rock world, so a blast anywhere can reach it. Same arrangement as
// g_towers and g_minions.
g_rocks: ^Ore_Chunk_World

ore_chunk_world_init :: proc(world: ^Ore_Chunk_World) {
	world^ = {}
	world.next_id = 1
	g_rocks = world
}

ore_chunk_world_reset :: proc(world: ^Ore_Chunk_World) {
	for i in 0 ..< MAX_ORE_CHUNKS {
		world.chunks[i].active = false
	}
	world.count = 0
	world.blast_count = 0
}

rock_blast :: proc(at: vec3, radius, speed: f32) {
	if g_rocks == nil || g_rocks.blast_count >= MAX_ROCK_BLASTS || radius <= 0 {
		return
	}
	g_rocks.blasts[g_rocks.blast_count] = {at, radius, speed}
	g_rocks.blast_count += 1
}

// A free slot, or the oldest rock that nobody is using. Refusing to pay out
// reads as the tower not breaking, so a full floor recycles instead; a rock in
// a hopper has already been delivered and is never the one to go.
@(private = "file")
ore_chunk_claim :: proc(world: ^Ore_Chunk_World) -> ^Ore_Chunk {
	slot := -1
	oldest := f32(-1)
	for i in 0 ..< MAX_ORE_CHUNKS {
		c := &world.chunks[i]
		if !c.active {
			slot = i
			world.count += 1
			break
		}
		if !c.in_hopper && !c.held && c.age > oldest {
			oldest = c.age
			slot = i
		}
	}
	if slot < 0 {
		return nil
	}
	c := &world.chunks[slot]
	c^ = Ore_Chunk{active = true, id = world.next_id, rot = ROCK_QUAT_IDENTITY}
	world.next_id += 1
	if world.next_id == 0 {
		world.next_id = 1
	}
	return c
}

// Cube root of the ore in it, so twice the ore is twice the rock. Whole
// centimetres: that is what the wire carries, and the server collides with
// exactly the rock everyone sees.
ore_chunk_radius_for :: proc(amount: f32) -> f32 {
	u := max(amount / CHUNK_ORE_BASE, 0.05)
	r := clampf(CHUNK_RADIUS_REF * math.pow(u, 1.0 / 3.0), CHUNK_RADIUS_MIN, CHUNK_RADIUS_MAX)
	return math.round(r * 100) / 100
}

// Make a rock and say how it is moving.
ore_chunk_spawn :: proc(world: ^Ore_Chunk_World, kind: Ore_Kind, at: vec3, amount: f32, vel: vec3) -> ^Ore_Chunk {
	if world == nil || ore_index_of(kind) < 0 || amount <= 0 {
		return nil
	}
	c := ore_chunk_claim(world)
	if c == nil {
		return nil
	}
	c.ore = kind
	c.pos = at
	c.vel = vel
	c.amount = amount
	c.radius = ore_chunk_radius_for(amount)
	h := hash_u32(u32(c.id) * 2246822519 + 911)
	c.shape = u8(h % ROCK_SHAPES)
	// Any attitude, and a tumble. A shower of rocks that all fell the same way
	// up would be the same picture stamped eight times.
	unit :: proc(h: u32, shift: u32) -> f32 {
		return f32((h >> shift) & 0xFF) / 127.5 - 1
	}
	c.rot = rock_quat_norm({unit(h, 0), unit(h, 8), unit(h, 16), unit(h, 24)})
	k := hash_u32(h + 77)
	c.spin = vec3{unit(k, 0), unit(k, 8), unit(k, 16)} * 7
	return c
}

// A rock knocked loose at a point: up and away, in a direction of its own or
// along `out` when the caller knows which way is off the rock face.
ore_chunk_spawn_loose :: proc(world: ^Ore_Chunk_World, kind: Ore_Kind, at: vec3, amount: f32, out := vec3{}) -> ^Ore_Chunk {
	if world == nil {
		return nil
	}
	h := hash_u32(u32(world.next_id) * 1597334677 + 31)
	a := f32(h & 0xFFFF) / f32(0x10000) * (2 * PI_F32)
	vel := vec3{math.cos(a) * 1.3, math.sin(a) * 1.3, 2.4 + f32(h >> 24) / 255} + out * 2.6
	return ore_chunk_spawn(world, kind, at, amount, vel)
}

ore_chunk_consume :: proc(world: ^Ore_Chunk_World, index: int) {
	if index < 0 || index >= MAX_ORE_CHUNKS {
		return
	}
	if world.chunks[index].active {
		world.chunks[index].active = false
		world.count -= 1
	}
}

// ---------------------------------------------------------------------------
// Shape
//
// Every rock is a dodecahedron with its faces pushed in by different amounts:
// twelve flat facets, no two the same size. It is described as six slabs, one
// axis each with a distance out along it both ways, because that is the
// cheapest thing for a shader to trace a ray against. The physics hull is the
// same twelve planes, so what a rock looks like and what it rests on agree.

ROCK_SHAPES :: 4
ROCK_AXES   :: 6

// Face normals of a dodecahedron, one of each opposite pair. Twin of ROCK_AXIS
// in shaders/scene.glsl.
ROCK_AXIS := [ROCK_AXES]vec3 {
	{0, 0.5257311, 0.8506508},
	{0, -0.5257311, 0.8506508},
	{0.5257311, 0.8506508, 0},
	{-0.5257311, 0.8506508, 0},
	{0.8506508, 0, 0.5257311},
	{0.8506508, 0, -0.5257311},
}

// How far each face sits from the middle, {along the axis, against it}. Only
// the proportions matter: rock_shapes_init scales each shape so its farthest
// corner is exactly one unit out.
@(private = "file")
ROCK_CUTS := [ROCK_SHAPES][ROCK_AXES][2]f32 {
	{{0.78, 0.92}, {1.00, 0.70}, {0.86, 0.98}, {0.72, 0.90}, {0.96, 0.80}, {0.84, 1.00}},
	{{0.64, 0.80}, {0.74, 0.66}, {1.02, 0.94}, {0.96, 1.04}, {0.88, 0.76}, {0.80, 0.92}},
	{{1.04, 0.84}, {0.90, 1.00}, {0.70, 0.76}, {0.82, 0.68}, {0.92, 0.78}, {0.74, 0.88}},
	{{0.90, 0.68}, {0.76, 0.94}, {0.94, 0.72}, {1.00, 0.86}, {0.66, 0.90}, {0.98, 0.74}},
}

ROCK_MAX_VERTS :: 32

rock_slabs:      [ROCK_SHAPES][ROCK_AXES][2]f32
rock_verts:      [ROCK_SHAPES][ROCK_MAX_VERTS]vec3
rock_vert_count: [ROCK_SHAPES]int

@(init)
rock_shapes_init :: proc "contextless" () {
	context = runtime.default_context()
	for s in 0 ..< ROCK_SHAPES {
		n: [ROCK_AXES * 2]vec3
		d: [ROCK_AXES * 2]f32
		for a in 0 ..< ROCK_AXES {
			n[a * 2], d[a * 2] = ROCK_AXIS[a], ROCK_CUTS[s][a][0]
			n[a * 2 + 1], d[a * 2 + 1] = -ROCK_AXIS[a], ROCK_CUTS[s][a][1]
		}
		// A corner is where three faces meet inside all the others.
		far := f32(0)
		count := 0
		for i in 0 ..< len(n) {
			for j in i + 1 ..< len(n) {
				for k in j + 1 ..< len(n) {
					jk := cross_vec3(n[j], n[k])
					det := dot_vec3(n[i], jk)
					if abs(det) < 1e-3 {
						continue
					}
					p := (jk * d[i] + cross_vec3(n[k], n[i]) * d[j] + cross_vec3(n[i], n[j]) * d[k]) / det
					inside := true
					for m in 0 ..< len(n) {
						if dot_vec3(n[m], p) > d[m] + 1e-4 {
							inside = false
							break
						}
					}
					for m in 0 ..< count {
						if len2_vec3(rock_verts[s][m] - p) < 1e-6 {
							inside = false
							break
						}
					}
					if !inside {
						continue
					}
					assert(count < ROCK_MAX_VERTS, "rock shape has too many corners")
					rock_verts[s][count] = p
					count += 1
					far = max(far, len_vec3(p))
				}
			}
		}
		assert(count >= 12 && far > 0.5, "rock shape did not close")
		for m in 0 ..< count {
			rock_verts[s][m] /= far
		}
		for a in 0 ..< ROCK_AXES {
			rock_slabs[s][a] = {ROCK_CUTS[s][a][0] / far, ROCK_CUTS[s][a][1] / far}
		}
		rock_vert_count[s] = count
	}
}

// ---------------------------------------------------------------------------
// Rotations, just enough of them

rock_quat_norm :: proc(q: Rock_Quat) -> Rock_Quat {
	l := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
	if l < 1e-6 {
		return ROCK_QUAT_IDENTITY
	}
	return q / l
}

rock_quat_axis :: proc(axis: vec3, angle: f32) -> Rock_Quat {
	s := math.sin(angle * 0.5)
	return {axis.x * s, axis.y * s, axis.z * s, math.cos(angle * 0.5)}
}

rock_quat_mul :: proc(a, b: Rock_Quat) -> Rock_Quat {
	return {
		a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
		a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
		a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
		a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
	}
}

// Straight-line blend, the short way round. Two samples of a tumbling rock are
// a thirtieth of a second apart, where this and a proper slerp cannot be told
// apart.
rock_quat_lerp :: proc(a, b: Rock_Quat, t: f32) -> Rock_Quat {
	to := b
	if a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w < 0 {
		to = -b
	}
	return rock_quat_norm(a + (to - a) * t)
}

rock_quat_rotate :: proc(q: Rock_Quat, v: vec3) -> vec3 {
	u := vec3{q.x, q.y, q.z}
	t := cross_vec3(u, v) * 2
	return v + t * q.w + cross_vec3(u, t)
}
