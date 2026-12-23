package main

import "core:fmt"
import "core:math"
import "core:slice"

// Ore tower authority: a spiral of bumps, each with HP.
//
// Gameplay is an array of overlapping ore nodes on a tapered helix. Node_ID is
// identity. Spiral position is a function of array index (slot 0 on the floor,
// last slot a crown on the axis) so a bite leaves a hole instead of sliding a
// healthier neighbour under the aim. HP is still sorted for bookkeeping; that
// sort must not move geometry. Hits address the Node_ID found at the impact
// point.
//
// A bump's radius is a function of its HP (`tower_node_radius`), here and on
// the client, so chewing on one visibly shrinks the thing you are chewing on
// and the hitbox with it. That is the whole trick: the server stays the only
// authority, in 32 bytes a tower, and the player still sees rock come off.
//
// Holes stay until the column is cut: a run of three or more empty slots with
// live rock still above them. That rock hangs for a moment and then comes
// down -- live nodes pack into the lowest slots, the shaft shortens to the new
// cap, and identity (id, HP, who laid it) rides with the node. Minion hops
// still fill the first dead slot, which after a collapse is the new top.
//
// The centre is one team's tower at a time (`tower_holder`, `tower_hop`).
//
// Collision is the node spheres. The client bakes those same slots into a
// small distance-field volume on the GPU when they change (smooth-union +
// grain, shaders/vk/tower_bake.comp) and the scene shader marches that, so
// what is drawn is one welded column of ore whose surface sits on the
// spheres the server tests. The thin core is last-stand only: absent while
// the shell is up, drawn / raycast once few nodes remain. Collapse is a helix
// settle driven by collapse_t. See docs/TOWERS.md.

// ---------------------------------------------------------------------------
// Tuning

MAX_NODES_PER_TOWER :: 32
TOWER_NODES_GOLD    :: 24
TOWER_NODES_NEAR    :: 12
TOWER_NODES_FAR     :: 12

#assert(TOWER_NODES_GOLD <= MAX_NODES_PER_TOWER)
#assert(TOWER_NODES_NEAR <= MAX_NODES_PER_TOWER)
#assert(TOWER_NODES_FAR  <= MAX_NODES_PER_TOWER)
#assert(MAX_NODES_PER_TOWER <= 32) // GPU alive mask is two 16-bit floats

// Thin last-stand column. Nodes are the destructible shell; this stick only
// exists once the shell is stripped down to TOWER_CORE_EXPOSE_LIVE nodes.
CORE_RADIUS :: f32(0.55)
TOWER_CORE_EXPOSE_LIVE :: 2

// Phyllotaxis on a tapering cone. Consecutive slots are a golden step apart, so
// neighbours in space are Fibonacci parastichies -- overlapping blobs, with
// holes that read once a slot dies. Must stay in lockstep with shaders/scene.glsl.
SPIRAL_GOLDEN_ANGLE :: f32(2.399963229728653)

// Node spheres are one course of the column: slot 0 sits on the floor, the
// last slot kisses the cap. Radius is a fraction of the full-tower pitch so a
// dead slot is a missing course, not a boulder that was hanging through the
// floor. Wrap is the base helix radius as a fraction of node radius — tight
// enough that golden-angle neighbours overlap into a shaft once welded.
TOWER_NODE_RADIUS_STEPS :: f32(1.42)
TOWER_NODE_WRAP         :: f32(0.52)

// Silhouette: the helix necks in toward the top, and the last slot sits almost
// on the axis so the column has a crown instead of a grape stuck on the side.
TOWER_SPIRAL_TAPER :: f32(0.38)
TOWER_CROWN_RADIAL :: f32(0.10)
TOWER_CROWN_START  :: f32(0.82)

// The skin the bake puts on the bumps: how wide the weld between neighbours
// is and how deep the grain cuts, as fractions of the node radius, and how
// many grain cells there are to a metre of a half-metre bump. Collision stays
// on the spheres; the grain cuts inward, so the rock drawn is not outside them.
TOWER_WELD_K     :: f32(0.40)
TOWER_GRAIN_AMP  :: f32(0.12)
TOWER_GRAIN_FREQ :: f32(2.10)   // PYLON_GRAIN_FREQ in shaders/scene.glsl

// A bump is as big as it is healthy. Radius runs from full at full HP down to
// this fraction as the last of it is chewed off, on the server and the client
// alike: the rock a player watches shrink under a beam is the rock the server
// hits and stands players on. Full HP is exactly the full radius.
TOWER_ERODE_MIN :: f32(0.60)

// The picture. Each tower is baked into one slot of a 3D distance texture the
// scene shader marches (see shaders/vk/tower_bake.comp); a slot is this many
// voxels, stretched over that tower's own bounding box.
TOWER_GRID_XY :: 32
TOWER_GRID_Z  :: 128

// Same budget as a fodder. Mining applies combat damage (beam
// DPS on the bite cadence, projectile damage on a blast) so a slot dies like
// a wave body; gold still divides that incoming amount by toughness.
NODE_HP :: MINION_FODDER_HP

// Wire byte for one node. 0 is dead. Otherwise the low 6 bits are hp in
// 1..63 and the high 2 bits are the team that laid the node (0 means the
// tower's own ore — gold, until a wave spends a body on the centre).
// Sixty-three steps still cross the chip threshold; the two spare bits are
// how a rebuilt centre shows whose rock is whose without growing the packet.
NODE_HP_WIRE_LEVELS :: 63
NODE_LAID_SHIFT     :: 6

// Ore from a fully mined node. Paid once, when the node dies: one chunk on
// the ground maps to one dead slot. Chips scar the face but do not shed ore.
NODE_ORE_TEAM :: f32(8.0)
NODE_ORE_GOLD :: f32(18.0)

// One hop restores two nodes. Three free fodder over three waves put back 6,
// which is half of a 12-node lane tower. Own ore buys another fodder, not a
// bigger hop.
TOWER_DONATE_BASE :: 2

// Shader scars, not occupancy. Four is enough for a focused beam plus a
// couple of splash nicks; the shader reads this many per tower.
TOWER_WOUND_MAX :: 4
#assert(TOWER_WOUND_MAX * MAX_PYLONS == 28)

// Collapse: a hole of this many consecutive empty slots, with live rock
// still above it, is rock with nothing under it. It hangs for DELAY and
// then the column packs down, every time: cut a tower through and the top
// comes down on a clock you can count, not on a dice roll. Smaller holes
// are notches and stay. ANIM is the client settle.
TOWER_COLLAPSE_GAP   :: 3
TOWER_COLLAPSE_DELAY :: f32(0.60)
TOWER_COLLAPSE_ANIM  :: f32(0.90)

// ---------------------------------------------------------------------------
// Types

Node_ID :: u16

Tower_Node :: struct {
	id:      Node_ID,
	hp:      f32,
	max_hp:  f32,
	alive:   bool,
	// .None means "this tower's own ore". On the centre, a team id is the
	// wave that spent the body. Only one team has rock there at a time
	// (see `tower_hop`), so this is also who holds the centre.
	laid_by: Team_ID,
}

// Client-visual bite mark, tower-local. Collision ignores this; the shader
// powders the face so a chip reads before the node dies.
Tower_Wound :: struct {
	pos:    vec3,
	radius: f32,
}

Tower :: struct {
	pylon_id: Pylon_ID,
	base:     vec3,
	yaw:      f32,
	owner:    Team_ID,
	ore:      Ore_Kind,
	tough:    f32,
	seed:     f32,

	design_height: f32,
	design_radius: f32,
	node_radius:   f32,
	spiral_radius: f32,
	stack_step:    f32,

	nodes:        [MAX_NODES_PER_TOWER]Tower_Node,
	live_count:   int,
	max_count:    int,
	next_node_id: Node_ID,

	// rank 0 = highest HP. Sorting is bookkeeping only; spiral position is
	// a stable function of array index, not rank.
	sorted_indices: [MAX_NODES_PER_TOWER]int,

	core_height: f32,
	intact:      f32,
	version:     u32,

	ore_debt:   f32,
	// What the debt is owed in. The centre pays gold while it is the golden
	// tower and the holder's ore once a team has built there.
	debt_ore:   Ore_Kind,
	last_miner: Entity_ID,
	last_bite:  vec3,
	last_bite_n: vec3,

	wounds:      [TOWER_WOUND_MAX]Tower_Wound,
	wound_count: int,

	touched: bool,

	// Server: how long the current hole has been hanging.
	collapse_timer: f32,

	// Client visual only. Authority is the packed slots the moment the
	// server collapses; these let the shader corkscrew from the gappy
	// mask to the packed one. SDF welding can drive off collapse_t.
	collapse_from_mask:   u32,
	collapse_from_height: f32,
	collapse_t:           f32,

	// Client visual only: each slot's drawn radius as a fraction of
	// node_radius, easing toward what its HP says. A bump laid by a wave
	// swells in from nothing and a killed one is gone in a blink rather
	// than between two frames.
	shown: [MAX_NODES_PER_TOWER]f32,
	// Client visual only: the colour it last had rock in, so a team's last
	// bump does not flash gold in the blink it takes to vanish.
	shown_ore: Ore_Kind,
}

Tower_World :: struct {
	towers: [MAX_PYLONS]Tower,
	count:  int,
	dirty:  [MAX_PYLONS]bool,
}

g_towers: ^Tower_World

@(private = "file") tower_serial: u32 = 1

// ---------------------------------------------------------------------------
// Init / Reset

tower_world_init :: proc(world: ^Tower_World) {
	world.count = MAX_PYLONS
	for i in 0 ..< MAX_PYLONS {
		t := &world.towers[i]
		t^ = Tower{}
		t.pylon_id = Pylon_ID(i)
		t.base = pylon_base_position(i)
		t.base.z = WORLD_FLOOR_Z
		tower_configure(t, i)
		tower_build_full(t)
		world.dirty[i] = true
	}
	when WALLRUN_GEOMETRY_DEMO==6 { wallrun_ore_course_init(world) }
	g_towers = world
	tower_selftest()
	pick_selftest()
	fmt.printf("[Tower] %d shield-node towers (gold %d, near %d, far %d)\n",
		MAX_PYLONS, TOWER_NODES_GOLD, TOWER_NODES_NEAR, TOWER_NODES_FAR)
}

tower_world_reset :: proc(world: ^Tower_World) {
	for i in 0 ..< world.count {
		t := &world.towers[i]
		tower_build_full(t)
		t.touched = false
		t.ore_debt = 0
		world.dirty[i] = true
	}
	when WALLRUN_GEOMETRY_DEMO==6 { wallrun_ore_course_init(world) }
}

@(private = "file")
tower_configure :: proc(t: ^Tower, i: int) {
	if i == 0 {
		t.owner = .None
		t.ore = .Gold
		t.tough = PYLON_TOUGHNESS_GOLD
		t.max_count = TOWER_NODES_GOLD
		t.design_height = PYLON_GOLD_HEIGHT
		t.design_radius = PYLON_GOLD_RADIUS
	} else if i <= 3 {
		t.owner = team_from_index(i - 1)
		t.ore = team_ore(t.owner)
		t.tough = PYLON_TOUGHNESS_TEAM
		t.max_count = TOWER_NODES_NEAR
		t.design_height = PYLON_NEAR_HEIGHT
		t.design_radius = PYLON_NEAR_RADIUS
	} else {
		t.owner = team_from_index(i - 4)
		t.ore = team_ore(t.owner)
		t.tough = PYLON_TOUGHNESS_TEAM
		t.max_count = TOWER_NODES_FAR
		t.design_height = PYLON_FAR_HEIGHT
		t.design_radius = PYLON_FAR_RADIUS
	}
	tower_layout(t)
	h := hash_u32(u32(i) * 2654435761 + 17)
	t.seed = f32(h & 0xFFFF) / f32(0x10000) * 8
	t.yaw = f32((h >> 16) & 0xFFFF) / f32(0x10000) * (2 * PI_F32)
}

// Floor-to-cap packing for a full tower. Slot 0 sits on the floor, the last
// slot kisses the design height. A kill omits the sphere; it does not reflow
// the helix until a collapse packs live nodes into the lowest slots.
@(private = "file")
tower_layout :: proc(t: ^Tower) {
	n := t.max_count
	if n < 1 {
		n = 1
	}
	pitch := t.design_height / f32(n)
	r := pitch * TOWER_NODE_RADIUS_STEPS
	cap := t.design_height * 0.35
	if r > cap {
		r = cap
	}
	t.node_radius = r
	if n > 1 {
		t.stack_step = (t.design_height - 2 * r) / f32(n - 1)
	} else {
		t.stack_step = t.design_height
	}
	t.spiral_radius = r * TOWER_NODE_WRAP
}

tower_column_height :: proc(t: ^Tower, live: int) -> f32 {
	if live <= 0 {
		return 0
	}
	if live == 1 {
		h := 2 * t.node_radius
		if h > t.design_height {
			return t.design_height
		}
		return h
	}
	return 2 * t.node_radius + f32(live - 1) * t.stack_step
}

tower_build_full :: proc(t: ^Tower) {
	t.live_count = 0
	t.next_node_id = 1
	hp := NODE_HP
	for i in 0 ..< t.max_count {
		node := &t.nodes[i]
		node.id = t.next_node_id
		t.next_node_id += 1
		if t.next_node_id == 0 {
			t.next_node_id = 1
		}
		node.hp = hp
		node.max_hp = hp
		node.alive = true
		node.laid_by = .None
		t.live_count += 1
	}
	for i in t.max_count ..< MAX_NODES_PER_TOWER {
		t.nodes[i] = {}
	}
	tower_recompute(t)
	tower_resort_nodes(t)
	tower_clear_wounds(t)
	tower_clear_collapse_visual(t)
	tower_snap_shown(t)
	t.collapse_timer = 0
	tower_bump(t)
}

tower_highest_live :: proc(t: ^Tower) -> int {
	hi := -1
	n := t.max_count
	if n > MAX_NODES_PER_TOWER {
		n = MAX_NODES_PER_TOWER
	}
	for i in 0 ..< n {
		if t.nodes[i].alive {
			hi = i
		}
	}
	return hi
}

tower_recompute :: proc(t: ^Tower) {
	// Shaft covers the highest occupied slot so a live cap still sits
	// inside the bound, and a packed collapse actually shortens the tower.
	// Flattened towers drop the core so they stop blocking.
	if t.live_count <= 0 {
		t.core_height = 0
	} else {
		hi := tower_highest_live(t)
		t.core_height = tower_column_height(t, hi + 1)
	}
	t.intact = t.max_count > 0 ? f32(t.live_count) / f32(t.max_count) : 0
}

@(private = "file")
tower_bump :: proc(t: ^Tower) {
	tower_serial += 1
	if tower_serial == 0 {
		tower_serial = 1
	}
	t.version = tower_serial
}

@(private = "file")
tower_touch :: proc(world: ^Tower_World, t: ^Tower) {
	t.touched = true
	world.dirty[t.pylon_id] = true
	tower_bump(t)
}

// ---------------------------------------------------------------------------
// Geometry

tower_outer_radius :: proc(t: ^Tower) -> f32 {
	// The weld and the proud part of the grain sit a little past the spheres.
	pad := t.node_radius * (TOWER_WELD_K * 0.25 + TOWER_GRAIN_AMP)
	return t.spiral_radius + t.node_radius + pad
}

tower_core_exposed :: proc(t: ^Tower) -> bool {
	return t.live_count > 0 && t.live_count <= TOWER_CORE_EXPOSE_LIVE && t.core_height > 0.01
}

// Helix radius at a slot. Foot is full spiral_radius, shaft tapers, last slot
// is the crown. Twin of pylon_slot_radial in shaders/scene.glsl.
tower_slot_radial :: proc(t: ^Tower, array_index: int) -> f32 {
	n := t.max_count
	if n <= 1 {
		return t.spiral_radius * TOWER_CROWN_RADIAL
	}
	u := f32(array_index) / f32(n - 1)
	u2 := u * u
	rad := lerpf(t.spiral_radius, t.spiral_radius * TOWER_SPIRAL_TAPER, u2)
	if u > TOWER_CROWN_START {
		cap := (u - TOWER_CROWN_START) / (1 - TOWER_CROWN_START)
		rad = lerpf(rad, t.spiral_radius * TOWER_CROWN_RADIAL, cap * cap)
	}
	return rad
}

// Alive bits 0..max_count-1, packed for the GPU as two 16-bit integers.
// Do not bitcast a u32 through f32: a 32-node mask can look like NaN.
tower_alive_mask :: proc(t: ^Tower) -> u32 {
	mask: u32 = 0
	n := t.max_count
	if n > MAX_NODES_PER_TOWER {
		n = MAX_NODES_PER_TOWER
	}
	for k in 0 ..< n {
		if t.nodes[k].alive {
			mask |= u32(1) << u32(k)
		}
	}
	return mask
}

// Which way each slot leaves the axis: cosine and sine of its golden-angle turn.
// They are the same for every tower, and collision asks for a node's position
// many times a movement step. Worked out at startup rather than written down,
// so they are exactly what this platform's math.cos and math.sin return.
@(private = "file")
spiral_dirs: [MAX_NODES_PER_TOWER]vec2

@(init, private = "file")
spiral_dirs_init :: proc "contextless" () {
	for &d, k in spiral_dirs {
		angle := f32(k) * SPIRAL_GOLDEN_ANGLE
		d = {math.cos(angle), math.sin(angle)}
	}
}

// Node spiral position from ARRAY INDEX, not HP rank.
// Damage and death leave holes; only collapse reassigns indices.
tower_node_spiral_pos :: proc(t: ^Tower, array_index: int) -> vec3 {
	if array_index < 0 || array_index >= t.max_count {
		return {}
	}
	z := t.node_radius + f32(array_index) * t.stack_step
	dir := spiral_dirs[array_index]
	rad := tower_slot_radial(t, array_index)
	return {dir.x * rad, dir.y * rad, z}
}

// How big a bump with this much of its HP left is, as a fraction of the full
// node radius.
tower_erode_scale :: proc(hp_frac: f32) -> f32 {
	return 1 - (1 - TOWER_ERODE_MIN) * (1 - clampf(hp_frac, 0, 1))
}

// Collision radius of one slot: the node radius, eroded by its damage.
tower_node_radius :: proc(t: ^Tower, array_index: int) -> f32 {
	if array_index < 0 || array_index >= MAX_NODES_PER_TOWER {
		return 0
	}
	node := &t.nodes[array_index]
	if !node.alive {
		return 0
	}
	return t.node_radius * tower_erode_scale(node.hp / max(node.max_hp, 0.01))
}

tower_node_world_pos :: proc(t: ^Tower, array_index: int) -> vec3 {
	return tower_to_world(t, tower_node_spiral_pos(t, array_index))
}

tower_to_world :: proc(t: ^Tower, local: vec3) -> vec3 {
	s := math.sin(t.yaw)
	c := math.cos(t.yaw)
	return t.base + vec3{c * local.x - s * local.y, s * local.x + c * local.y, local.z}
}

tower_dir_to_world :: proc(t: ^Tower, v: vec3) -> vec3 {
	s := math.sin(t.yaw)
	c := math.cos(t.yaw)
	return {c * v.x - s * v.y, s * v.x + c * v.y, v.z}
}

tower_to_local :: proc(t: ^Tower, world_pos: vec3) -> vec3 {
	d := world_pos - t.base
	s := math.sin(-t.yaw)
	c := math.cos(-t.yaw)
	return {c * d.x - s * d.y, s * d.x + c * d.y, d.z}
}

tower_dir_to_local :: proc(t: ^Tower, v: vec3) -> vec3 {
	s := math.sin(-t.yaw)
	c := math.cos(-t.yaw)
	return {c * v.x - s * v.y, s * v.x + c * v.y, v.z}
}

// ---------------------------------------------------------------------------
// Sorting

Tower_Node_Sort_Key :: struct {
	hp:      f32,
	node_id: Node_ID,
	index:   int,
}

tower_resort_nodes :: proc(t: ^Tower) {
	keys: [MAX_NODES_PER_TOWER]Tower_Node_Sort_Key
	n := 0
	for i in 0 ..< t.max_count {
		if t.nodes[i].alive {
			keys[n] = {hp = t.nodes[i].hp, node_id = t.nodes[i].id, index = i}
			n += 1
		}
	}
	t.live_count = n
	if n > 1 {
		slice.sort_by(keys[:n], proc(a, b: Tower_Node_Sort_Key) -> bool {
			if a.hp != b.hp {
				return a.hp > b.hp
			}
			return a.node_id < b.node_id
		})
	}
	for rank in 0 ..< n {
		t.sorted_indices[rank] = keys[rank].index
	}
	for rank in n ..< MAX_NODES_PER_TOWER {
		t.sorted_indices[rank] = -1
	}
}

tower_node_at_rank :: proc(t: ^Tower, rank: int) -> ^Tower_Node {
	if rank < 0 || rank >= t.live_count {
		return nil
	}
	idx := t.sorted_indices[rank]
	if idx < 0 || idx >= t.max_count {
		return nil
	}
	return &t.nodes[idx]
}

// ---------------------------------------------------------------------------
// Queries

tower_get :: proc(world: ^Tower_World, id: Pylon_ID) -> ^Tower {
	if int(id) >= world.count {
		return nil
	}
	return &world.towers[id]
}

tower_standing :: proc(world: ^Tower_World, id: Pylon_ID) -> bool {
	t := tower_get(world, id)
	return t != nil && t.live_count > 0
}

// Whose rock this is. A lane tower is its owner's for good. The centre is
// nobody's while it is the golden tower or a bare stump, and afterwards
// belongs to whichever team has bumps standing on it.
tower_holder :: proc(t: ^Tower) -> Team_ID {
	if t == nil {
		return .None
	}
	if t.owner != .None {
		return t.owner
	}
	for i := t.max_count - 1; i >= 0; i -= 1 {
		if t.nodes[i].alive {
			return t.nodes[i].laid_by
		}
	}
	return .None
}

// You cannot chew your own rock. Gold is everybody's.
tower_mineable_by :: proc(t: ^Tower, team: Team_ID) -> bool {
	holder := tower_holder(t)
	return holder == .None || holder != team
}

// What a dead node pays in, and what the tower draws as: its holder's ore,
// or its own when nobody holds it. One colour per tower, always.
tower_yield_ore :: proc(t: ^Tower) -> Ore_Kind {
	if t == nil {
		return .None
	}
	if t.owner == .None {
		if holder := tower_holder(t); holder != .None {
			return team_ore(holder)
		}
	}
	return t.ore
}

ore_node_amount :: proc(kind: Ore_Kind) -> f32 {
	return kind == .Gold ? NODE_ORE_GOLD : NODE_ORE_TEAM
}

tower_node_ore :: proc(t: ^Tower) -> f32 {
	return ore_node_amount(tower_yield_ore(t))
}

// Remaining HP over the original full tower, including chips. `intact` is
// still live_count / max_count for scoring and rebuild; this is what the
// shader and HUD use so a grind reads before the first node dies.
tower_mass_frac :: proc(t: ^Tower) -> f32 {
	if t == nil || t.max_count <= 0 {
		return 0
	}
	sum: f32 = 0
	cap: f32 = 0
	for i in 0 ..< t.max_count {
		cap += max(t.nodes[i].max_hp, 0)
		if t.nodes[i].alive {
			sum += max(t.nodes[i].hp, 0)
		}
	}
	if cap <= 0.01 {
		return t.intact
	}
	return clampf(sum / cap, 0, 1)
}

tower_clear_wounds :: proc(t: ^Tower) {
	t.wounds = {}
	t.wound_count = 0
}

// Two quant steps of the 8-bit wire. Pack/unpack of the same HP must not look
// like a chip, or every snapshot would stamp a scar.
tower_hp_wire_eps :: proc(max_hp: f32) -> f32 {
	// Half a wire step. An identical unpack does not scar; crossing a bucket does.
	return max(max_hp, 0.01) * (0.5 / f32(NODE_HP_WIRE_LEVELS))
}

// Outer skin of a node, away from the core. Mining from a lane hits this
// face, so a scar stamped here stays on the beam at the stable slot.
tower_node_outward_face :: proc(t: ^Tower, center: vec3, radius: f32) -> vec3 {
	xy := vec3{center.x, center.y, 0}
	if len2_vec3(xy) < 0.0001 {
		return center + vec3{radius, 0, 0}
	}
	return center + norm_vec3(xy) * radius
}

tower_stamp_wound :: proc(t: ^Tower, pos: vec3, radius: f32) {
	if t == nil || t.node_radius < 0.05 {
		return
	}
	r := clampf(radius, t.node_radius * 0.18, t.node_radius * 0.80)
	merge_r := t.node_radius * 0.70
	merge_r2 := merge_r * merge_r
	for i in 0 ..< t.wound_count {
		w := &t.wounds[i]
		d := pos - w.pos
		if d.x * d.x + d.y * d.y + d.z * d.z <= merge_r2 {
			w.pos = {(w.pos.x + pos.x) * 0.5, (w.pos.y + pos.y) * 0.5, (w.pos.z + pos.z) * 0.5}
			w.radius = min(t.node_radius * 0.80, w.radius + r * 0.40)
			return
		}
	}
	if t.wound_count < TOWER_WOUND_MAX {
		t.wounds[t.wound_count] = {pos, r}
		t.wound_count += 1
		return
	}
	smallest := 0
	for i in 1 ..< TOWER_WOUND_MAX {
		if t.wounds[i].radius < t.wounds[smallest].radius {
			smallest = i
		}
	}
	t.wounds[smallest] = {pos, r}
}

tower_donate_count :: proc(build_r: f32) -> int {
	_ = build_r
	return TOWER_DONATE_BASE
}

tower_node_at_point :: proc(t: ^Tower, wp: vec3, pad: f32) -> (node_id: Node_ID, array_index: int, ok: bool) {
	// Nearest surface, not nearest centre: bumps are different sizes once
	// they have been chewed on, and the one a point is deepest inside is the
	// one it is touching.
	local := tower_to_local(t, wp)
	best_gap := f32(1e9)
	best_d2 := f32(1e9)
	best_index := -1
	best_id := Node_ID(0)
	for idx in 0 ..< t.max_count {
		node := &t.nodes[idx]
		if !node.alive {
			continue
		}
		pos := tower_node_spiral_pos(t, idx)
		dx := local.x - pos.x
		dy := local.y - pos.y
		dz := local.z - pos.z
		reach := tower_node_radius(t, idx) + pad
		d2 := dx * dx + dy * dy + dz * dz
		if d2 > reach * reach {
			continue
		}
		gap := math.sqrt(d2) - tower_node_radius(t, idx)
		if gap < best_gap || (gap == best_gap && d2 <= best_d2) {
			best_gap = gap
			best_d2 = d2
			best_index = idx
			best_id = node.id
		}
	}
	if best_index < 0 {
		return 0, -1, false
	}
	return best_id, best_index, true
}

tower_in_bound :: proc(t: ^Tower, wp: vec3, pad: f32) -> bool {
	dx := wp.x - t.base.x
	dy := wp.y - t.base.y
	max_r := tower_outer_radius(t) + pad
	if dx * dx + dy * dy > max_r * max_r {
		return false
	}
	if wp.z < t.base.z - pad || wp.z > t.base.z + t.core_height + pad {
		return false
	}
	return true
}

tower_blocks_point :: proc(world: ^Tower_World, wp: vec3, pad: f32) -> bool {
	for i in 0 ..< world.count {
		t := &world.towers[i]
		if t.live_count == 0 {
			continue
		}
		if !tower_in_bound(t, wp, pad) {
			continue
		}
		local := tower_to_local(t, wp)
		if tower_core_exposed(t) {
			core_r := CORE_RADIUS + pad
			if local.z >= -pad && local.z <= t.core_height + pad {
				if local.x * local.x + local.y * local.y <= core_r * core_r {
					return true
				}
			}
		}
		if _, _, hit := tower_node_at_point(t, wp, pad); hit {
			return true
		}
	}
	return false
}

tower_raycast :: proc(world: ^Tower_World, ro, rd: vec3, max_t: f32) -> (t: f32, id: Pylon_ID, node_id: Node_ID, hit: bool) {
	rd_len := len_vec3(rd)
	if rd_len < 1e-8 {
		return 0, 0, 0, false
	}
	rdn := rd / rd_len
	best := max_t
	found_tower := -1
	found_node := Node_ID(0)

	for i in 0 ..< world.count {
		tw := &world.towers[i]
		if tw.live_count == 0 {
			continue
		}
		local_ro := tower_to_local(tw, ro)
		local_rd := tower_dir_to_local(tw, rdn)
		outer := tower_outer_radius(tw)
		_, _, clip_hit := tower_bound_clip(local_ro, local_rd, -0.02, tw.core_height + 0.02, outer, best)
		if !clip_hit {
			continue
		}

		for idx in 0 ..< tw.max_count {
			node := &tw.nodes[idx]
			if !node.alive {
				continue
			}
			center := tower_node_world_pos(tw, idx)
			if d, ok := ray_sphere_hit(ro, rdn, center, tower_node_radius(tw, idx), best); ok {
				best = d
				found_tower = i
				found_node = node.id
			}
		}
		if tower_core_exposed(tw) {
			if d, ok := ray_cylinder_hit(ro, rdn, tw.base, CORE_RADIUS, tw.core_height, best); ok {
				best = d
				found_tower = i
				found_node = 0
			}
		}
	}

	if found_tower < 0 {
		return 0, 0, 0, false
	}
	return best, Pylon_ID(found_tower), found_node, true
}

tower_bound_clip :: proc(ro, rd: vec3, z0, z1, radius: f32, max_t: f32) -> (t0, t1: f32, hit: bool) {
	enter := f32(0)
	exit := max_t

	if abs(rd.z) < 1e-6 {
		if ro.z < z0 || ro.z > z1 {
			return 0, 0, false
		}
	} else {
		inv := 1 / rd.z
		a := (z0 - ro.z) * inv
		b := (z1 - ro.z) * inv
		if a > b {
			a, b = b, a
		}
		enter = max(enter, a)
		exit = min(exit, b)
	}

	qa := rd.x * rd.x + rd.y * rd.y
	qc := ro.x * ro.x + ro.y * ro.y - radius * radius
	if qa < 1e-12 {
		if qc > 0 {
			return 0, 0, false
		}
	} else {
		qb := ro.x * rd.x + ro.y * rd.y
		disc := qb * qb - qa * qc
		if disc < 0 {
			return 0, 0, false
		}
		root := math.sqrt(disc)
		enter = max(enter, (-qb - root) / qa)
		exit = min(exit, (-qb + root) / qa)
	}

	if enter > exit {
		return 0, 0, false
	}
	return max(enter, 0), exit, true
}

tower_normal_world :: proc(world: ^Tower_World, id: Pylon_ID, wp: vec3, contact_pad: f32 = -1) -> vec3 {
	t := tower_get(world, id)
	if t == nil {
		return {0, 0, 1}
	}
	local := tower_to_local(t, wp)

	// Movement has an exact padded contact. A broader nearest-node query can
	// return a sloping sphere that was never hit instead of the exposed core.
	// Other callers retain their existing nearest-node estimate by default.
	_, idx, ok := tower_node_at_point(t, wp, contact_pad>=0 ? contact_pad : t.node_radius)
	if ok {
		pos := tower_node_spiral_pos(t, idx)
		d := local - pos
		if len2_vec3(d) > 0.01 {
			return tower_dir_to_world(t, norm_vec3(d))
		}
	}

	if tower_core_exposed(t) && local.z >= 0 && local.z <= t.core_height {
		n := norm_vec3(vec3{local.x, local.y, 0})
		if len2_vec3(n) > 0.01 {
			return tower_dir_to_world(t, n)
		}
	}
	return {0, 0, 1}
}

tower_column_top_world :: proc(world: ^Tower_World, id: Pylon_ID, wp: vec3) -> (pos: vec3, ok: bool) {
	t := tower_get(world, id)
	if t == nil {
		return {}, false
	}
	local := tower_to_local(t, wp)
	local.z = t.core_height
	return tower_to_world(t, local), true
}

tower_at_point :: proc(world: ^Tower_World, wp: vec3, pad: f32) -> (id: Pylon_ID, ok: bool) {
	for i in 0 ..< world.count {
		t := &world.towers[i]
		if t.live_count == 0 {
			continue
		}
		if !tower_in_bound(t, wp, pad) {
			continue
		}
		local := tower_to_local(t, wp)
		if tower_core_exposed(t) {
			core_r := CORE_RADIUS + pad
			if local.z >= -pad && local.z <= t.core_height + pad {
				if local.x * local.x + local.y * local.y <= core_r * core_r {
					return Pylon_ID(i), true
				}
			}
		}
		if _, _, hit := tower_node_at_point(t, wp, pad); hit {
			return Pylon_ID(i), true
		}
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// Mining / rebuild

tower_mine :: proc(
	world:  ^Tower_World,
	id:     Pylon_ID,
	at:     vec3,
	radius: f32,
	amount: f32,
	miner:  Entity_ID,
	team:   Team_ID,
) -> (ore: f32, ok: bool) {
	t := tower_get(world, id)
	if t == nil || t.live_count == 0 {
		return 0, false
	}
	if !tower_mineable_by(t, team) {
		return 0, false
	}

	local := tower_to_local(t, at)
	reach := max(radius, t.node_radius * 1.15)
	reach2 := reach * reach

	// Collect by array index. A kill cannot slide a neighbour under this
	// splash; only a later collapse reassigns slots.
	hit_idx: [MAX_NODES_PER_TOWER]int
	n_hit := 0
	for idx in 0 ..< t.max_count {
		node := &t.nodes[idx]
		if !node.alive {
			continue
		}
		pos := tower_node_spiral_pos(t, idx)
		dx := local.x - pos.x
		dy := local.y - pos.y
		dz := local.z - pos.z
		if dx * dx + dy * dy + dz * dz > reach2 {
			continue
		}
		hit_idx[n_hit] = idx
		n_hit += 1
	}

	if n_hit == 0 {
		// A strike on the last-stand core, or one that lands a hair short of
		// the surface, snaps onto the nearest live node so it still bites.
		fallback2 := (reach + t.node_radius) * (reach + t.node_radius)
		best_i := -1
		best_d2 := fallback2
		for idx in 0 ..< t.max_count {
			node := &t.nodes[idx]
			if !node.alive {
				continue
			}
			pos := tower_node_spiral_pos(t, idx)
			dx := local.x - pos.x
			dy := local.y - pos.y
			dz := local.z - pos.z
			d2 := dx * dx + dy * dy + dz * dz
			if d2 < best_d2 {
				best_d2 = d2
				best_i = idx
			}
		}
		if best_i >= 0 {
			hit_idx[0] = best_i
			n_hit = 1
		}
	}

	if n_hit == 0 {
		return 0, false
	}
	return tower_damage_nodes(world, t, hit_idx[:n_hit], at, amount, miner)
}

// One pick strike: the bump the swing hit and nothing beside it, found by its
// `Node_ID` so a re-sort between aim and impact cannot move it. Node 0 is the
// last-stand core (or rock that died under the swing); that falls back to the
// nearest live bump, the way a graze always has.
tower_strike :: proc(
	world:   ^Tower_World,
	id:      Pylon_ID,
	node_id: Node_ID,
	at:      vec3,
	amount:  f32,
	miner:   Entity_ID,
	team:    Team_ID,
) -> (ore: f32, ok: bool) {
	t := tower_get(world, id)
	if t == nil || t.live_count == 0 || !tower_mineable_by(t, team) {
		return 0, false
	}
	if node_id != 0 {
		for idx in 0 ..< t.max_count {
			if t.nodes[idx].alive && t.nodes[idx].id == node_id {
				hit := [1]int{idx}
				return tower_damage_nodes(world, t, hit[:], at, amount, miner)
			}
		}
	}
	return tower_mine(world, id, at, MINE_BITE_MIN_R, amount, miner, team)
}

// Take `amount` (before toughness) off each of `hit_idx`, pay ore for the
// kills, scar the face at `at`.
@(private = "file")
tower_damage_nodes :: proc(world: ^Tower_World, t: ^Tower, hit_idx: []int, at: vec3, amount: f32, miner: Entity_ID) -> (ore: f32, ok: bool) {
	local := tower_to_local(t, at)
	damage := amount / max(t.tough, 0.01)

	// Read before the kills: the last bump of a team's centre tower still
	// pays that team's ore, not the gold the bare stump reverts to.
	yield_kind := tower_yield_ore(t)
	yield := ore_node_amount(yield_kind)

	removed: f32 = 0
	killed := 0
	hit_n := vec3{0, 0, 1}
	for idx in hit_idx {
		if idx < 0 || idx >= t.max_count {
			continue
		}
		node := &t.nodes[idx]
		if !node.alive {
			continue
		}
		before := node.hp
		node.hp -= damage
		if node.hp < 0 {
			node.hp = 0
		}
		lost := before - node.hp
		if lost <= 0 {
			continue
		}
		removed += lost
		if node.hp <= 0 {
			node.alive = false
			node.laid_by = .None
			killed += 1
			ore += yield
		}
	}

	if removed <= 0 {
		return 0, false
	}
	if killed > 0 {
		t.debt_ore = yield_kind
	}

	t.last_miner = miner
	t.last_bite = local
	if _, idx, node_ok := tower_node_at_point(t, at, t.node_radius * 2); node_ok {
		pos := tower_node_spiral_pos(t, idx)
		d := local - pos
		if len2_vec3(d) > 0.01 {
			hit_n = norm_vec3(d)
		}
	}
	t.last_bite_n = hit_n
	tower_stamp_wound(t, t.last_bite, t.node_radius * (0.22 + 0.30 * clampf(removed / max(NODE_HP, 0.01), 0, 1)))
	tower_resort_nodes(t)
	tower_recompute(t)
	tower_touch(world, t)
	return ore, true
}

// Knock `count` bumps off the top. No ore: this is a rival wave spending
// bodies to pull a tower down, not a miner. Top first, so it never leaves
// a hole for the collapse rule to find.
tower_raze :: proc(world: ^Tower_World, id: Pylon_ID, count: int) -> (razed: int) {
	t := tower_get(world, id)
	if t == nil || count <= 0 {
		return 0
	}
	for i := t.max_count - 1; i >= 0 && razed < count; i -= 1 {
		node := &t.nodes[i]
		if !node.alive {
			continue
		}
		node^ = {}
		razed += 1
	}
	if razed == 0 {
		return 0
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	tower_clear_wounds(t)
	tower_touch(world, t)
	return razed
}

// A body spent on a tower.
//
// On a lane tower, or a centre that is bare or already yours, it lays
// `count` bumps. On a centre another team holds it knocks `count` of theirs
// off instead, and only what is left over once the stump is bare goes into
// your own. So the centre is one team's tower at a time: to raise yours you
// first have to take theirs down, bump for bump.
tower_hop :: proc(world: ^Tower_World, id: Pylon_ID, count: int, by: Team_ID) -> (built, razed: int) {
	t := tower_get(world, id)
	if t == nil || count <= 0 {
		return 0, 0
	}
	left := count
	if t.owner == .None {
		holder := tower_holder(t)
		if holder != by && t.live_count > 0 {
			razed = tower_raze(world, id, left)
			left -= razed
			if t.live_count > 0 {
				return 0, razed
			}
		}
	}
	if left > 0 {
		built, _ = tower_build(world, id, left, by)
	}
	return built, razed
}

// `by` is the wave that spent the bodies. Lane towers already draw as their
// owner; on the centre it is what makes the tower Ember, Tide, or Verdant
// instead of gold. Callers that can meet a rival's rock go through
// `tower_hop`.
tower_build :: proc(world: ^Tower_World, id: Pylon_ID, count: int, by: Team_ID = .None) -> (gained: int, ok: bool) {
	t := tower_get(world, id)
	if t == nil || count <= 0 {
		return 0, false
	}
	hp := NODE_HP
	for _ in 0 ..< count {
		if t.live_count >= t.max_count {
			break
		}
		placed := false
		for i in 0 ..< t.max_count {
			node := &t.nodes[i]
			if node.alive {
				continue
			}
			node.id = t.next_node_id
			t.next_node_id += 1
			if t.next_node_id == 0 {
				t.next_node_id = 1
			}
			node.hp = hp
			node.max_hp = hp
			node.alive = true
			node.laid_by = by
			gained += 1
			placed = true
			break
		}
		if !placed {
			break
		}
	}
	if gained == 0 {
		return 0, false
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	tower_clear_wounds(t)
	tower_touch(world, t)
	return gained, true
}

tower_build_point :: proc(world: ^Tower_World, id: Pylon_ID, turn: int) -> vec3 {
	t := tower_get(world, id)
	if t == nil {
		return {}
	}
	z := t.core_height
	a := f32(turn) * SPIRAL_GOLDEN_ANGLE
	r := CORE_RADIUS * 0.8
	return {math.cos(a) * r, math.sin(a) * r, z}
}

tower_credit_ore :: proc(world: ^Tower_World, id: Pylon_ID, ore: f32) {
	t := tower_get(world, id)
	if t == nil {
		return
	}
	t.ore_debt += ore
}

tower_reserve :: proc(world: ^Tower_World, id: Pylon_ID) -> f32 {
	t := tower_get(world, id)
	if t == nil {
		return 0
	}
	return f32(t.live_count) * tower_node_ore(t)
}

// ---------------------------------------------------------------------------
// Collapse

tower_packed_mask :: proc(live: int) -> u32 {
	if live <= 0 {
		return 0
	}
	if live >= 32 {
		return 0xFFFFFFFF
	}
	return (u32(1) << u32(live)) - 1
}

tower_is_packed :: proc(t: ^Tower) -> bool {
	return tower_alive_mask(t) == tower_packed_mask(t.live_count)
}

// Longest consecutive dead run that still has live rock above it. Trailing
// empties at the cap do not count: compacting them would be a no-op.
tower_longest_unsupported_gap :: proc(t: ^Tower) -> int {
	best := 0
	run := 0
	n := t.max_count
	if n > MAX_NODES_PER_TOWER {
		n = MAX_NODES_PER_TOWER
	}
	for i in 0 ..< n {
		if t.nodes[i].alive {
			if run > best {
				best = run
			}
			run = 0
		} else {
			run += 1
		}
	}
	return best
}

tower_collapse_pending :: proc(t: ^Tower) -> bool {
	if t.live_count <= 0 {
		return false
	}
	if tower_is_packed(t) {
		return false
	}
	return tower_longest_unsupported_gap(t) >= TOWER_COLLAPSE_GAP
}

// Pack live nodes into the lowest slots. Identity and HP ride with the node.
// Returns whether anything actually moved.
tower_compact_nodes :: proc(t: ^Tower) -> bool {
	write := 0
	moved := false
	n := t.max_count
	if n > MAX_NODES_PER_TOWER {
		n = MAX_NODES_PER_TOWER
	}
	for read in 0 ..< n {
		if !t.nodes[read].alive {
			continue
		}
		if write != read {
			t.nodes[write] = t.nodes[read]
			t.nodes[read] = {}
			moved = true
		}
		write += 1
	}
	return moved
}

tower_collapse_apply :: proc(world: ^Tower_World, t: ^Tower) -> bool {
	if t == nil || !tower_compact_nodes(t) {
		return false
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	tower_clear_wounds(t)
	tower_touch(world, t)
	return true
}

tower_collapse_tick :: proc(world: ^Tower_World, t: ^Tower, dt: f32) {
	if !tower_collapse_pending(t) {
		t.collapse_timer = 0
		return
	}
	t.collapse_timer += dt
	if t.collapse_timer < TOWER_COLLAPSE_DELAY {
		return
	}
	t.collapse_timer = 0
	tower_collapse_apply(world, t)
}

tower_clear_collapse_visual :: proc(t: ^Tower) {
	t.collapse_from_mask = 0
	t.collapse_from_height = 0
	t.collapse_t = 0
}

tower_begin_collapse_visual :: proc(t: ^Tower, from_mask: u32, from_height: f32) {
	t.collapse_from_mask = from_mask
	t.collapse_from_height = from_height
	t.collapse_t = 1
	tower_snap_shown(t)
}

tower_collapse_ease :: proc(t: f32) -> f32 {
	u := clampf(1 - t, 0, 1)
	return u * u * (3 - 2 * u)
}

// The n-th set bit of an alive mask: which slot the n-th live bump stood in.
tower_nth_set_bit :: proc(mask: u32, n: int) -> int {
	seen := 0
	for i in 0 ..< MAX_NODES_PER_TOWER {
		if mask & (u32(1) << u32(i)) != 0 {
			if seen == n {
				return i
			}
			seen += 1
		}
	}
	return n
}

// Where a live bump is drawn. Its slot, except during a settle: then the
// `rank`-th live bump corkscrews down from the slot it held before the
// collapse to the one it holds now, slumping toward the axis on the way.
tower_node_display_pos :: proc(t: ^Tower, array_index: int, rank: int) -> vec3 {
	c := tower_node_spiral_pos(t, array_index)
	if t.collapse_t <= 0.001 {
		return c
	}
	from := tower_node_spiral_pos(t, tower_nth_set_bit(t.collapse_from_mask, rank))
	u := tower_collapse_ease(t.collapse_t)
	c = from + (c - from) * u
	sag := math.sin(u * PI_F32)
	c.x *= 1 - 0.16 * sag
	c.y *= 1 - 0.16 * sag
	c.z -= t.node_radius * 0.10 * sag
	return c
}

// What a slot's drawn radius is heading for, as a fraction of node_radius.
tower_shown_target :: proc(t: ^Tower, array_index: int) -> f32 {
	node := &t.nodes[array_index]
	if !node.alive {
		return 0
	}
	return tower_erode_scale(node.hp / max(node.max_hp, 0.01))
}

// Snap every slot to its target: a rebuild from nothing, or a settle, where
// the slots have just been dealt out again and easing would cross them over.
tower_snap_shown :: proc(t: ^Tower) {
	for i in 0 ..< MAX_NODES_PER_TOWER {
		t.shown[i] = i < t.max_count ? tower_shown_target(t, i) : 0
	}
}

// This tower's slot of the baked grid, in its own frame: the corner of voxel
// (0,0,0) and the size of one voxel. Fixed for the life of the tower, and two
// voxels clear of the widest and tallest the rock can be, so the field is
// open air on every face of the slot.
tower_grid_box :: proc(t: ^Tower) -> (lo, cell: vec3) {
	half := t.spiral_radius + t.node_radius * (1 + TOWER_WELD_K * 0.25 + TOWER_GRAIN_AMP * 0.25)
	half = max(half, CORE_RADIUS + 0.05)
	cxy := 2 * half / f32(TOWER_GRID_XY - 4)
	cz := (max(t.design_height, 0.5) + 0.2) / f32(TOWER_GRID_Z - 4)
	cell = {cxy, cxy, cz}
	lo = {-0.5 * f32(TOWER_GRID_XY) * cxy, -0.5 * f32(TOWER_GRID_XY) * cxy, -0.1 - 2 * cz}
	return
}

tower_display_core_height :: proc(t: ^Tower) -> f32 {
	if t.collapse_t <= 0.001 {
		return t.core_height
	}
	u := tower_collapse_ease(t.collapse_t)
	return t.collapse_from_height * (1 - u) + t.core_height * u
}

tower_world_visual_tick :: proc(world: ^Tower_World, dt: f32) {
	step := dt / TOWER_COLLAPSE_ANIM
	if step < 0 {
		step = 0
	}
	for i in 0 ..< world.count {
		t := &world.towers[i]
		if t.live_count > 0 || t.shown_ore == .None {
			t.shown_ore = tower_display_ore(t)
		}
		// A bump shrinks under a beam about as fast as the bites land and
		// swells in a little slower, so a wave's rock visibly arrives.
		for k in 0 ..< t.max_count {
			target := tower_shown_target(t, k)
			diff := target - t.shown[k]
			if abs(diff) < 0.004 {
				t.shown[k] = target
				continue
			}
			rate: f32 = diff < 0 ? 18 : 7
			t.shown[k] += diff * (1 - math.exp(-rate * dt))
		}
		if t.collapse_t <= 0 {
			continue
		}
		t.collapse_t -= step
		if t.collapse_t < 0 {
			t.collapse_t = 0
		}
	}
}

tower_unpack_is_collapse :: proc(old_mask: u32, old_live: int, new_mask: u32, new_live: int) -> bool {
	if old_live != new_live || new_live <= 0 {
		return false
	}
	if old_mask == new_mask {
		return false
	}
	if new_mask != tower_packed_mask(new_live) {
		return false
	}
	return old_mask != tower_packed_mask(old_live)
}

// ---------------------------------------------------------------------------
// Wire

tower_pack_nodes :: proc(t: ^Tower, dst: []u8) -> int {
	if len(dst) < MAX_NODES_PER_TOWER {
		return 0
	}
	for i in 0 ..< MAX_NODES_PER_TOWER {
		dst[i] = 0
	}
	for i in 0 ..< t.max_count {
		node := &t.nodes[i]
		if !node.alive || node.hp <= 0 {
			continue
		}
		dst[i] = tower_pack_node_byte(node^)
	}
	return MAX_NODES_PER_TOWER
}

// Low 6 bits: hp 1..63. High 2 bits: Team_ID 0..3. A zero byte is dead,
// so a live node never stores a zero hp field.
tower_pack_node_byte :: proc(node: Tower_Node) -> u8 {
	if !node.alive || node.hp <= 0 {
		return 0
	}
	q := u8(clampf(node.hp / max(node.max_hp, 0.01) * f32(NODE_HP_WIRE_LEVELS), 1, f32(NODE_HP_WIRE_LEVELS)))
	team := u8(node.laid_by)
	if team > 3 {
		team = 0
	}
	return q | (team << NODE_LAID_SHIFT)
}

tower_unpack_node_byte :: proc(q: u8) -> (hp_frac: f32, laid: Team_ID, alive: bool) {
	if q == 0 {
		return 0, .None, false
	}
	laid = Team_ID((q >> NODE_LAID_SHIFT) & 3)
	hp_q := int(q) & NODE_HP_WIRE_LEVELS
	if hp_q < 1 {
		hp_q = 1
	}
	return f32(hp_q) / f32(NODE_HP_WIRE_LEVELS), laid, true
}

// What a tower draws as. Kept as its own name because the renderer and HUD
// ask "what colour", not "what does it pay".
tower_display_ore :: proc(t: ^Tower) -> Ore_Kind {
	return tower_yield_ore(t)
}

tower_stamp_unpack_chips :: proc(t: ^Tower, had: [MAX_NODES_PER_TOWER]bool, old_hp: [MAX_NODES_PER_TOWER]f32, old_pos: [MAX_NODES_PER_TOWER]vec3) {
	n_chip := 0
	for i in 0 ..< t.max_count {
		eps := tower_hp_wire_eps(max(t.nodes[i].max_hp, old_hp[i]))
		if had[i] && old_hp[i] > t.nodes[i].hp + eps {
			n_chip += 1
		}
	}
	// A live bite hits a handful of overlapping nodes. A full GameState
	// catch-up chips most of the tower at once; skip scars there.
	if n_chip <= 0 || n_chip > TOWER_WOUND_MAX * 2 {
		return
	}
	for i in 0 ..< t.max_count {
		eps := tower_hp_wire_eps(max(t.nodes[i].max_hp, old_hp[i]))
		if !had[i] || old_hp[i] <= t.nodes[i].hp + eps {
			continue
		}
		lost := (old_hp[i] - t.nodes[i].hp) / max(old_hp[i], 0.01)
		face := tower_node_outward_face(t, old_pos[i], max(tower_node_radius(t, i), t.node_radius * TOWER_ERODE_MIN))
		tower_stamp_wound(t, face, t.node_radius * (0.22 + 0.30 * clampf(lost, 0, 1)))
	}
}

tower_unpack_nodes :: proc(t: ^Tower, src: []u8) {
	if len(src) < t.max_count {
		return
	}
	old_live := t.live_count
	old_mask := tower_alive_mask(t)
	old_height := t.core_height
	old_pos: [MAX_NODES_PER_TOWER]vec3
	old_hp: [MAX_NODES_PER_TOWER]f32
	had: [MAX_NODES_PER_TOWER]bool
	for idx in 0 ..< t.max_count {
		if !t.nodes[idx].alive {
			continue
		}
		old_pos[idx] = tower_node_spiral_pos(t, idx)
		old_hp[idx] = t.nodes[idx].hp
		had[idx] = true
	}

	hp_max := NODE_HP
	changed := false
	for i in 0 ..< t.max_count {
		node := &t.nodes[i]
		if node.max_hp <= 0 {
			node.max_hp = hp_max
		}
		if node.id == 0 {
			node.id = Node_ID(i + 1)
		}
		q := src[i]
		frac, laid, alive := tower_unpack_node_byte(q)
		if !alive {
			if node.alive || node.hp != 0 || node.laid_by != .None {
				changed = true
			}
			node.alive = false
			node.hp = 0
			node.laid_by = .None
			continue
		}
		hp := frac * node.max_hp
		if !node.alive || node.laid_by != laid || abs(node.hp - hp) > 0.02 {
			changed = true
		}
		node.alive = true
		node.hp = hp
		node.laid_by = laid
	}
	for i in t.max_count ..< MAX_NODES_PER_TOWER {
		if t.nodes[i].alive {
			changed = true
		}
		t.nodes[i] = {}
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	new_mask := tower_alive_mask(t)
	if tower_unpack_is_collapse(old_mask, old_live, new_mask, t.live_count) {
		tower_begin_collapse_visual(t, old_mask, old_height)
		tower_clear_wounds(t)
	} else {
		if old_mask != new_mask {
			tower_clear_collapse_visual(t)
		}
		if t.live_count > old_live {
			tower_clear_wounds(t)
		} else {
			tower_stamp_unpack_chips(t, had, old_hp, old_pos)
		}
	}
	if changed {
		tower_bump(t)
	}
}

tower_collect_dirty :: proc(world: ^Tower_World, dst: []Pylon_ID) -> int {
	n := 0
	for i in 0 ..< world.count {
		if !world.dirty[i] {
			continue
		}
		if n >= len(dst) {
			break
		}
		dst[n] = Pylon_ID(i)
		n += 1
	}
	return n
}

tower_clear_dirty :: proc(world: ^Tower_World, ids: []Pylon_ID) {
	for id in ids {
		if int(id) < world.count {
			world.dirty[id] = false
		}
	}
}

// ---------------------------------------------------------------------------
// Tick

tower_world_tick :: proc(world: ^Tower_World, chunks: ^Ore_Chunk_World, dt: f32) {
	for i in 0 ..< world.count {
		t := &world.towers[i]
		tower_collapse_tick(world, t, dt)
		// One dead node = one rock carrying that node's full ore. Splash that
		// kills N nodes credits N * node_ore, so this loop emits N rocks.
		kind := t.debt_ore
		if kind == .None {
			kind = t.ore
		}
		payout := ore_node_amount(kind)
		shed := 0
		for t.ore_debt + 0.001 >= payout && payout > 0.001 {
			t.ore_debt -= payout
			local := t.last_bite
			if len2_vec3(local) < 0.01 {
				local = {t.spiral_radius, 0, t.core_height * 0.5}
			}
			wp := tower_to_world(t, local)
			// Off the face it was cut from, clear of the bumps still standing.
			// A cut that drops the whole top pays out many rocks from the one
			// bite, so they come out up the column instead of on one spot.
			out := norm_vec3(vec3{wp.x - t.base.x, wp.y - t.base.y, 0})
			face := t.base + out * (tower_outer_radius(t) + 0.1)
			at := vec3{face.x, face.y, wp.z + 0.3 + f32(shed % 12) * 0.45}
			ore_chunk_spawn_loose(chunks, kind, at, payout, out)
			shed += 1
		}
	}
}

// ---------------------------------------------------------------------------
// Self-test

@(private = "file")
tower_selftest_ran: bool

// The pickaxe against a real lane tower: the cadence, a spell putting it
// away, and a strike taking exactly the bump it was aimed at.
pick_selftest :: proc() {
	@(static) ran: bool
	if ran {
		return
	}
	ran = true

	// The stroke clock: one slam per period while the rock stays in front.
	p: Pick_State
	assert(!pick_swinging(p), "a zero pick is at rest")
	dt := f32(1.0 / 60.0)
	slams := 0
	for _ in 0 ..< 600 {
		if pick_step(&p, dt, true, false) {
			slams += 1
		}
	}
	span := f32(10.0)
	want := int(span / PICK_PERIOD)
	assert(slams >= want - 1 && slams <= want + 1, "the pick slams once a period")
	assert(pick_swinging(p), "still swinging at rock")

	// A spell puts it away at once and keeps it away for the quiet.
	assert(!pick_step(&p, dt, true, true), "no slam while casting")
	assert(!pick_swinging(p), "casting puts the pick away")
	quiet_ticks := 0
	for !pick_step(&p, dt, true, false) && quiet_ticks < 600 {
		quiet_ticks += 1
	}
	assert(f32(quiet_ticks) * dt >= PICK_CAST_QUIET_S, "the pick waits out the quiet after a cast")

	// A swing that loses the rock finishes and stops.
	pick_reset(&p)
	assert(!pick_step(&p, dt, false, false), "no rock, no swing")
	assert(!pick_swinging(p), "a pick does not start on nothing")
	_ = pick_step(&p, dt, true, false)
	steps := 0
	for pick_swinging(p) && steps < 600 {
		_ = pick_step(&p, dt, false, false)
		steps += 1
	}
	assert(!pick_swinging(p) && f32(steps) * dt <= PICK_PERIOD, "a swing that lost its rock ends with its stroke")

	// A strike on one bump of a lane tower.
	world: Tower_World
	world.count = 1
	t := &world.towers[0]
	t.pylon_id = 0
	t.base = pylon_base_position(1)
	t.base.z = WORLD_FLOOR_Z
	tower_configure(t, 1)
	tower_build_full(t)
	assert(t.owner != .None, "pylon 1 is a lane tower")
	miner := Team_ID.None
	for team in TEAMS {
		if tower_mineable_by(t, team) && team != t.owner {
			miner = team
			break
		}
	}
	assert(miner != .None, "someone can mine a lane tower")
	if t.owner != .None {
		assert(!tower_mineable_by(t, t.owner), "nobody picks their own rock")
	}

	target := 0
	centre := tower_node_world_pos(t, target)
	away := norm_vec3(vec3{centre.x - t.base.x, centre.y - t.base.y, 0})
	eye := centre + away * (tower_node_radius(t, target) + 1.0)
	dir := norm_vec3(centre - eye)
	at, dist, id, node, ok := pick_aim(&world, eye, dir, miner)
	assert(ok && id == 0 && dist <= PICK_REACH_M, "rock a metre off the face is in reach")
	_, _, _, _, far := pick_aim(&world, eye + away * PICK_REACH_M, dir, miner)
	assert(!far, "rock past the reach is not")
	if t.owner != .None {
		_, _, _, _, own := pick_aim(&world, eye, dir, t.owner)
		assert(!own, "the owner's pick does not come out at its own rock")
	}

	hp_before: [MAX_NODES_PER_TOWER]f32
	for k in 0 ..< t.max_count {
		hp_before[k] = t.nodes[k].hp
	}
	struck_id := node
	_, mined := tower_strike(&world, id, node, at, PICK_DAMAGE, 1, miner)
	assert(mined, "the strike lands")
	changed := 0
	for k in 0 ..< t.max_count {
		if t.nodes[k].hp != hp_before[k] {
			changed += 1
			assert(t.nodes[k].id == struck_id, "the strike takes the bump it was aimed at")
		}
	}
	assert(changed == 1, "one strike, one bump")
	strikes := 1
	for t.live_count == t.max_count && strikes < 20 {
		_, _ = tower_strike(&world, id, struck_id, at, PICK_DAMAGE, 1, miner)
		strikes += 1
	}
	assert(strikes == int(math.ceil(NODE_HP * t.tough / PICK_DAMAGE)), "a lane bump takes the strikes its HP says")
}

tower_selftest :: proc() {
	if tower_selftest_ran {
		return
	}
	tower_selftest_ran = true

	world: Tower_World
	world.count = 1
	t := &world.towers[0]
	t.pylon_id = 0
	t.owner = .None
	t.ore = .Gold
	t.tough = 1
	t.max_count = 8
	t.design_height = 8
	t.design_radius = 2.4
	tower_layout(t)
	tower_build_full(t)
	assert(t.live_count == 8, "full tower live_count")
	assert(abs(t.core_height - t.design_height) < 0.001, "full tower meets the cap")
	seen: [MAX_NODES_PER_TOWER]bool
	for rank in 0 ..< t.live_count {
		idx := t.sorted_indices[rank]
		assert(idx >= 0 && idx < t.max_count, "sorted index in range")
		assert(!seen[idx], "sorted indices unique")
		seen[idx] = true
		assert(t.nodes[idx].alive, "sorted node alive")
	}

	// Fractional chip must register and scar, but does not pay ore.
	pos := tower_node_world_pos(t, 0)
	slot5_before := tower_node_spiral_pos(t, 5)
	ore, ok := tower_mine(&world, 0, pos, t.node_radius, 0.60, 1, .Alpha)
	assert(ok, "fractional chip mines")
	assert(ore == 0, "chip does not yield ore (only death does)")
	assert(t.live_count == 8, "chip does not kill")
	assert(world.dirty[0], "chip dirties wire")
	assert(t.wound_count > 0, "chip stamps a scar")
	near := false
	for i in 0 ..< t.wound_count {
		d := t.wounds[i].pos - t.last_bite
		if len2_vec3(d) < (t.node_radius * 1.5) * (t.node_radius * 1.5) {
			near = true
		}
	}
	assert(near, "scar sits on the bite")
	assert(tower_mass_frac(t) < 1, "chip lowers mass")
	assert(t.intact == 1, "chip does not change intact")
	slot5_after_chip := tower_node_spiral_pos(t, 5)
	assert(abs(slot5_after_chip.x - slot5_before.x) < 0.0001, "chip does not move slot 5 x")
	assert(abs(slot5_after_chip.y - slot5_before.y) < 0.0001, "chip does not move slot 5 y")
	assert(abs(slot5_after_chip.z - slot5_before.z) < 0.0001, "chip does not move slot 5 z")

	base := tower_node_spiral_pos(t, 0)
	assert(abs(base.z - t.node_radius) < 0.001, "slot 0 sits on the floor")
	radial := math.sqrt(base.x * base.x + base.y * base.y)
	assert(abs(radial - t.spiral_radius) < 0.001, "slot 0 on the spiral")
	top := tower_node_spiral_pos(t, t.max_count - 1)
	assert(abs(top.z + t.node_radius - t.design_height) < 0.001, "last slot kisses the cap")
	crown := math.sqrt(top.x * top.x + top.y * top.y)
	assert(crown < t.spiral_radius * TOWER_CROWN_RADIAL + 0.02, "last slot is the crown")
	assert(crown < radial * 0.35, "crown sits tighter than the foot")
	assert(!tower_core_exposed(t), "full shell hides the last-stand core")
	assert(abs(t.core_height - tower_column_height(t, t.max_count)) < 0.001, "standing core stays at design height")

	same: [MAX_NODES_PER_TOWER]u8
	tower_pack_nodes(t, same[:])
	wounds_before := t.wound_count
	tower_unpack_nodes(t, same[:])
	assert(t.wound_count == wounds_before, "identical unpack does not add scars")

	// Isolated kill: one low-HP slot dies, neighbours keep their positions,
	// ore pays exactly one node, core does not shrink.
	for i in 0 ..< t.max_count {
		t.nodes[i].hp = t.nodes[i].max_hp
		t.nodes[i].alive = true
	}
	t.nodes[3].hp = 0.05
	tower_resort_nodes(t)
	tower_recompute(t)
	kill_pos := tower_node_world_pos(t, 3)
	slot7_before := tower_node_spiral_pos(t, 7)
	ore, ok = tower_mine(&world, 0, kill_pos, t.node_radius, 0.60, 1, .Alpha)
	assert(ok, "kill bite mines")
	assert(!t.nodes[3].alive, "low slot dies")
	assert(t.nodes[7].alive, "far slot survives a local bite")
	assert(abs(ore - tower_node_ore(t)) < 0.001, "one death pays one node of ore")
	slot7_after := tower_node_spiral_pos(t, 7)
	assert(abs(slot7_after.x - slot7_before.x) < 0.0001, "kill does not move slot 7 x")
	assert(abs(slot7_after.y - slot7_before.y) < 0.0001, "kill does not move slot 7 y")
	assert(abs(slot7_after.z - slot7_before.z) < 0.0001, "kill does not move slot 7 z")
	assert(abs(t.core_height - t.design_height) < 0.001, "kill leaves the shaft at design height")
	assert((tower_alive_mask(t) & (u32(1) << 3)) == 0, "dead slot cleared in alive mask")
	assert((tower_alive_mask(t) & (u32(1) << 7)) != 0, "live slot set in alive mask")

	// Kill splash must visit every overlapping node even as they die.
	t.tough = 0.01
	_, ok = tower_mine(&world, 0, pos, t.node_radius * 3, 50, 1, .Alpha)
	assert(ok, "kill splash mines")
	assert(t.live_count < 8, "kill splash reduces live_count")
	if t.live_count > 0 {
		hi := tower_highest_live(t)
		assert(abs(t.core_height - tower_column_height(t, hi + 1)) < 0.001, "shaft covers the highest live slot")
	} else {
		assert(t.core_height == 0, "flattened tower drops the core")
	}
	floor_pos := tower_node_spiral_pos(t, 0)
	assert(abs(floor_pos.z - t.node_radius) < 0.001, "slot 0 still on the floor after splash")
	cap_pos := tower_node_spiral_pos(t, t.max_count - 1)
	assert(abs(cap_pos.z + t.node_radius - t.design_height) < 0.001, "last slot still at the design cap")
	for rank in 0 ..< t.live_count {
		node := tower_node_at_rank(t, rank)
		assert(node != nil && node.alive, "post-kill ranks are live")
		if rank > 0 {
			prev := tower_node_at_rank(t, rank - 1)
			assert(prev.hp >= node.hp, "hp desc after resort")
		}
	}

	wire: [MAX_NODES_PER_TOWER]u8
	n := tower_pack_nodes(t, wire[:])
	assert(n == MAX_NODES_PER_TOWER, "pack fills the wire slot")
	alive := t.live_count
	tower_unpack_nodes(t, wire[:])
	assert(t.live_count == alive, "unpack preserves live_count")

	before := t.live_count
	gained, built := tower_build(&world, 0, 2)
	assert(built, "donate builds")
	assert(gained > 0, "donate gained")
	assert(t.live_count == min(before + gained, t.max_count), "donate live_count")
	hi_rebuild := tower_highest_live(t)
	assert(abs(t.core_height - tower_column_height(t, hi_rebuild + 1)) < 0.001, "rebuild shaft covers the highest live slot")
	assert(t.wound_count == 0, "rebuild clears scars")

	// Analytic ray from outside hits the node we aimed at.
	center := tower_node_world_pos(t, 0)
	if !t.nodes[0].alive {
		for i in 0 ..< t.max_count {
			if t.nodes[i].alive {
				center = tower_node_world_pos(t, i)
				break
			}
		}
	}
	ro := center + vec3{6, 0, 0}
	rd := norm_vec3(center - ro)
	_, _, _, hit := tower_raycast(&world, ro, rd, 20)
	assert(hit, "raycast hits a standing tower")

	// A dead slot is omitted from collision; a live neighbour stays hittable.
	tower_build_full(t)
	t.nodes[2].alive = false
	t.nodes[2].hp = 0
	tower_resort_nodes(t)
	tower_recompute(t)
	dead_center := tower_node_world_pos(t, 2)
	live_center := tower_node_world_pos(t, 3)
	_, dead_idx, dead_ok := tower_node_at_point(t, dead_center, 0.01)
	assert(!dead_ok || dead_idx != 2, "dead slot is not a hit")
	_, live_idx, live_ok := tower_node_at_point(t, live_center, 0.05)
	assert(live_ok && live_idx == 3, "live neighbour still found at its slot")

	// Two-hole gap is stable; three empty with live rock above is eligible.
	tower_build_full(t)
	t.nodes[2].alive = false
	t.nodes[2].hp = 0
	t.nodes[3].alive = false
	t.nodes[3].hp = 0
	tower_resort_nodes(t)
	tower_recompute(t)
	assert(tower_longest_unsupported_gap(t) == 2, "two-hole gap length")
	assert(!tower_collapse_pending(t), "two-hole gap does not collapse")
	for _ in 0 ..< 8 {
		tower_collapse_tick(&world, t, TOWER_COLLAPSE_DELAY)
	}
	assert(!t.nodes[2].alive && t.nodes[4].alive, "two-hole gap stays put")

	tower_build_full(t)
	t.nodes[5].alive = false
	t.nodes[5].hp = 0
	t.nodes[6].alive = false
	t.nodes[6].hp = 0
	t.nodes[7].alive = false
	t.nodes[7].hp = 0
	tower_resort_nodes(t)
	tower_recompute(t)
	assert(tower_longest_unsupported_gap(t) == 0, "trailing empties are not a hole")
	assert(!tower_collapse_pending(t), "a missing cap does not collapse")
	assert(abs(t.core_height - tower_column_height(t, 5)) < 0.001, "missing cap shortens the shaft")

	tower_build_full(t)
	for i in 1 ..= 3 {
		t.nodes[i].alive = false
		t.nodes[i].hp = 0
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	assert(tower_longest_unsupported_gap(t) == 3, "three-hole gap length")
	assert(tower_collapse_pending(t), "three-hole gap is eligible")
	assert(abs(t.core_height - t.design_height) < 0.001, "gappy tower stays as tall as the cap")
	cap_id := t.nodes[7].id
	cap_hp := t.nodes[7].hp
	gappy_mask := tower_alive_mask(t)
	gappy_h := t.core_height
	gappy_live := t.live_count
	gappy_wire: [MAX_NODES_PER_TOWER]u8
	tower_pack_nodes(t, gappy_wire[:])
	assert(tower_collapse_apply(&world, t), "three-hole gap packs")
	assert(t.live_count == gappy_live, "collapse does not kill nodes")
	assert(tower_is_packed(t), "collapse packs to the floor")
	assert(t.nodes[4].id == cap_id && t.nodes[4].hp == cap_hp, "cap identity rides down")
	assert(!t.nodes[5].alive && !t.nodes[7].alive, "high slots empty after pack")
	assert(t.core_height < gappy_h, "collapse shortens the shaft")
	assert(abs(t.core_height - tower_column_height(t, t.live_count)) < 0.001, "packed shaft matches live span")
	assert(!tower_collapse_pending(t), "packed tower is not eligible")
	packed_wire: [MAX_NODES_PER_TOWER]u8
	tower_pack_nodes(t, packed_wire[:])
	tower_unpack_nodes(t, gappy_wire[:])
	tower_clear_collapse_visual(t)
	assert(!tower_is_packed(t), "gappy unpack restored holes")
	tower_unpack_nodes(t, packed_wire[:])
	assert(t.collapse_t == 1, "packed unpack starts the settle")
	assert(t.collapse_from_mask == gappy_mask, "settle remembers the gappy mask")
	assert(abs(t.collapse_from_height - gappy_h) < 0.001, "settle remembers the tall shaft")
	assert(t.wound_count == 0, "collapse does not stamp fake scars")

	before_top := t.live_count
	gained_top, built_top := tower_build(&world, 0, 1)
	assert(built_top && gained_top == 1, "donate after collapse")
	assert(t.nodes[before_top].alive, "donate grows the packed cap")
	assert(tower_is_packed(t), "donate on a packed tower stays packed")

	// Tick path: a 3-gap hangs for the delay and then packs, every time.
	tower_build_full(t)
	for i in 0 ..= 2 {
		t.nodes[i].alive = false
		t.nodes[i].hp = 0
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	assert(tower_collapse_pending(t), "hollow base is eligible")
	tower_collapse_tick(&world, t, TOWER_COLLAPSE_DELAY * 0.5)
	assert(!tower_is_packed(t), "unsupported rock hangs for the delay")
	tower_collapse_tick(&world, t, TOWER_COLLAPSE_DELAY * 0.6)
	assert(tower_is_packed(t), "then it comes down, no dice")
	assert(t.nodes[0].alive && !t.nodes[5].alive, "base collapse drops the remaining shell")
	assert(t.core_height < t.design_height, "base collapse shrinks the tower")

	// Production layouts: shell and core share the pylon's floor and ceiling.
	counts := [3]int{TOWER_NODES_GOLD, TOWER_NODES_NEAR, TOWER_NODES_FAR}
	heights := [3]f32{PYLON_GOLD_HEIGHT, PYLON_NEAR_HEIGHT, PYLON_FAR_HEIGHT}
	for k in 0 ..< 3 {
		p: Tower
		p.max_count = counts[k]
		p.design_height = heights[k]
		p.ore = .Ember
		p.tough = 1
		tower_layout(&p)
		tower_build_full(&p)
		assert(p.design_height < WORLD_CEIL_Z, "production pylon fits under the arena ceiling")
		assert(p.live_count == p.max_count, "production live_count")
		assert(abs(p.core_height - p.design_height) < 0.002, "production full tower is floor to cap")
		lo := tower_node_spiral_pos(&p, 0)
		assert(abs(lo.z - p.node_radius) < 0.002, "production slot 0 on the floor")
		hi := tower_node_spiral_pos(&p, p.max_count - 1)
		assert(abs(hi.z + p.node_radius - p.design_height) < 0.002, "production last slot at the cap")
		assert(p.node_radius < p.design_height / f32(p.max_count) * 2, "nodes are one course, not the old hex boulders")
		p.nodes[0].alive = false
		p.nodes[0].hp = 0
		tower_resort_nodes(&p)
		tower_recompute(&p)
		assert(abs(p.core_height - p.design_height) < 0.002, "production shaft stays up through holes")
		hi2 := tower_node_spiral_pos(&p, p.max_count - 1)
		assert(abs(hi2.z - hi.z) < 0.0001, "production cap slot does not move after a floor kill")
		cap_r := math.sqrt(hi.x * hi.x + hi.y * hi.y)
		assert(cap_r < p.spiral_radius * 0.35, "production crown sits near the axis")
	}

	// Last-stand core only appears once the shell is stripped.
	tower_build_full(t)
	for i in 2 ..< t.max_count {
		t.nodes[i].alive = false
		t.nodes[i].hp = 0
	}
	tower_resort_nodes(t)
	tower_recompute(t)
	assert(t.live_count == 2, "two nodes left")
	assert(tower_core_exposed(t), "stripped tower shows the last-stand core")

	// The centre is one team's tower at a time. Whoever has rock there holds
	// it; a rival body knocks that rock off before it can lay its own.
	{
		cw: Tower_World
		cw.count = 1
		ct := &cw.towers[0]
		ct.pylon_id = 0
		ct.owner = .None
		ct.ore = .Gold
		ct.tough = 1
		ct.max_count = 8
		ct.design_height = 4
		tower_layout(ct)
		tower_build_full(ct)
		assert(tower_display_ore(ct) == .Gold, "an untouched centre is still gold")
		assert(tower_holder(ct) == .None, "nobody holds the golden tower")
		assert(tower_mineable_by(ct, .Alpha) && tower_mineable_by(ct, .Beta), "gold is everybody's")
		assert(tower_node_ore(ct) == NODE_ORE_GOLD, "gold pays gold")
		assert(tower_raze(&cw, 0, 8) == 8 && ct.live_count == 0, "raze clears the stump")
		assert(tower_holder(ct) == .None && tower_display_ore(ct) == .Gold, "a bare stump is nobody's")

		b0, r0 := tower_hop(&cw, 0, 3, .Alpha)
		assert(b0 == 3 && r0 == 0, "first team on a bare stump builds")
		assert(tower_holder(ct) == .Alpha, "three bumps make it theirs")
		assert(tower_display_ore(ct) == .Ember, "and it is their colour, all of it")
		assert(!tower_mineable_by(ct, .Alpha), "the holder cannot chew its own tower")
		assert(tower_mineable_by(ct, .Beta), "a rival can")
		assert(tower_node_ore(ct) == NODE_ORE_TEAM, "a team's bump pays team ore, not gold")

		b1, r1 := tower_hop(&cw, 0, 2, .Beta)
		assert(b1 == 0 && r1 == 2, "a rival body knocks theirs off first")
		assert(ct.live_count == 1 && tower_holder(ct) == .Alpha, "what is left is still the first team's")
		assert(tower_is_packed(ct), "razing takes the top, so nothing is left hanging")
		b2, r2 := tower_hop(&cw, 0, 2, .Beta)
		assert(r2 == 1 && b2 == 1, "the leftover after the last bump goes into your own")
		assert(tower_holder(ct) == .Beta && tower_display_ore(ct) == .Tide, "now it is the rival's tower")
		for i in 0 ..< ct.max_count {
			if ct.nodes[i].alive {
				assert(ct.nodes[i].laid_by == .Beta, "never two colours in one tower")
			}
		}
		b3, r3 := tower_hop(&cw, 0, 2, .Beta)
		assert(b3 == 2 && r3 == 0 && ct.live_count == 3, "the holder just builds")

		// A rival miner takes a bump: it pays the holder's ore, in the
		// holder's colour, even when it was the last one standing.
		_ = tower_raze(&cw, 0, 2)
		assert(ct.live_count == 1, "one bump left")
		_, held := tower_mine(&cw, 0, tower_node_world_pos(ct, 0), 0.5, NODE_HP * 2, 1, .Beta)
		assert(!held, "the holder's own beam does nothing")
		paid, mined := tower_mine(&cw, 0, tower_node_world_pos(ct, 0), 0.5, NODE_HP * 2, 1, .Alpha)
		assert(mined && paid == NODE_ORE_TEAM && ct.live_count == 0, "the last bump pays team ore")
		assert(ct.debt_ore == .Tide, "and the chunk is the holder's ore, not gold")

		// Who laid it rides the wire with the HP.
		_, _ = tower_hop(&cw, 0, 4, .Alpha)
		wire: [MAX_NODES_PER_TOWER]u8
		tower_pack_nodes(ct, wire[:])
		assert(wire[0] == u8(NODE_HP_WIRE_LEVELS | (1 << NODE_LAID_SHIFT)), "full ember bump packs team into the high bits")
		for i in 0 ..< ct.max_count {
			ct.nodes[i].laid_by = .None
		}
		tower_unpack_nodes(ct, wire[:])
		assert(ct.nodes[0].laid_by == .Alpha && ct.nodes[3].laid_by == .Alpha, "unpack restores who laid each bump")
		assert(tower_holder(ct) == .Alpha && tower_display_ore(ct) == .Ember, "holder survives the wire")
	}

	// Erosion: a chewed bump is a smaller bump, for the ray and the picture.
	{
		ew: Tower_World
		ew.count = 1
		et := &ew.towers[0]
		et.ore = .Ember
		et.tough = 1
		et.max_count = 8
		et.design_height = 4
		tower_layout(et)
		tower_build_full(et)
		assert(abs(tower_node_radius(et, 0) - et.node_radius) < 0.0001, "a full bump is full size")
		et.nodes[0].hp = et.nodes[0].max_hp * 0.5
		half := tower_node_radius(et, 0)
		assert(half < et.node_radius && half > et.node_radius * TOWER_ERODE_MIN, "half HP is visibly smaller")
		et.nodes[0].hp = 0.001
		assert(abs(tower_node_radius(et, 0) - et.node_radius * TOWER_ERODE_MIN) < 0.01, "nearly dead is the floor size, not a speck")
	}
}
