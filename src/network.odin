package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"

// Nexus Arena UDP protocol.
//
// Client → Server
//   Hello            probe; server answers with Lobby
//   Join{token,team,name}  request a team under a name; server answers Welcome or Lobby(reject)
//   Input            newest tick + up to 3 redundant inputs (loss tolerant)
// Server → Client
//   Lobby            team populations + join verdict + the token a Join must echo
//   Welcome          entity id + team
//   Snapshot         per-client world state, 30Hz, nearest-N entities
//   GameState        match / tower node HP / team wallets, 10Hz
//   Rocks            every loose rock that is moving, 30Hz, the same to everyone
//   Roster           who is playing and how they are doing, 2Hz, everyone
//
// The snapshot is interest-managed: it carries the nearest handful of bodies
// because that is all you can see. Names and the scoreline are the opposite
// shape -- you need them for players you cannot see, and they barely change --
// so they ride their own slow packet instead of inflating every body in every
// snapshot and squeezing out the bodies themselves.
//
// Combat events do belong in the snapshot: they are per-client, they are
// wanted the instant they happen, and they are gone a second later.
//
// A datagram's sender is whatever it claims to be, so nobody is given a seat,
// and the stream of snapshots that comes with one, until they have shown they
// can read what is sent to that address: a Join has to carry the token from a
// Lobby. Until then the server answers with nothing longer than what it was
// sent (JOIN_REQUEST_MIN_BYTES), so it is no use for flooding someone else.
//
// Tower node HP is small enough to snapshot. GameState carries all seven
// towers every 10 Hz (joiners, catch-up). The 30 Hz snapshot carries up to
// two towers that changed this tick so cover you are standing in does not
// wait on the HUD packet.

PROTOCOL_VERSION :: u8(29)  // Join tokens; inputs carry the tick the player was looking at
MAX_PACKET_SIZE  :: 1400

Packet_Type :: enum u8 {
	Invalid             = 0,
	Client_Hello        = 1,
	Server_Snapshot     = 2,
	Server_Welcome      = 3,
	Server_GameState    = 4,
	Client_Join         = 5,
	Client_Input        = 6,
	Server_Lobby        = 7,
	Server_Roster       = 8,
	Client_Leave        = 9,
	Server_Rocks        = 10,
}

INPUT_REDUNDANCY :: 3

// Six bodies traded for the wave block below. A minion record is a quarter the
// size of a character's, so the swap is a net gain in things you can see: a
// lane brawl is fifteen players and fourteen minions rather than twenty-one
// players, and there were never twenty-one players in one place.
// One remote body funds the owner's exact wall-run state without raising the
// 1400-byte datagram ceiling. The local player is still always included.
MAX_SNAPSHOT_ENTITIES      :: 14
MAX_SNAPSHOT_MINIONS       :: 14
MAX_SNAPSHOT_PROJECTILES   :: 12
MAX_SNAPSHOT_STRIKES       :: 4
MAX_SNAPSHOT_BEAMS         :: 4
MAX_SNAPSHOT_COMBAT_EVENTS :: 8
MAX_SNAPSHOT_TOWERS        :: 2
MAX_SNAPSHOT_PADS          :: 4

// Everyone who can be in a match at once. Checked against MAX_CLIENTS +
// MAX_BOTS where those are in scope; the client build has neither, so the
// roster has to name its own bound.
MAX_ROSTER_ENTRIES :: 40

// ---------------------------------------------------------------------------
// Packet structs (host representation)

Client_Input_Packet :: struct {
	newest_tick: u32,
	count:       u8,
	inputs:      [INPUT_REDUNDANCY]Input_State, // [0] is newest (tick = newest_tick), [k] is newest_tick - k
}

Client_Join_Packet :: struct {
	token: u32,         // from the last Lobby; only a seated client's team switch goes without
	team:  Team_ID,
	name:  Player_Name, // what they would like to be called; the server decides
}

Lobby_Reject :: enum u8 {
	None = 0,
	Team_Most_Populated = 1,
	Server_Full = 2,
	Invalid_Team = 3,
	Address_Full = 4,     // MAX_SEATS_PER_ADDRESS
	Spectators_Full = 5,  // MAX_SPECTATORS
}

Server_Lobby_Packet :: struct {
	humans:    [TEAM_COUNT]u8,
	bots:      [TEAM_COUNT]u8,
	team_size: u8,
	reject:    Lobby_Reject,
	token:     u32,
}

Server_Welcome_Packet :: struct {
	your_entity_id: Entity_ID,
	team:           Team_ID,
}

Snapshot_Entity :: struct {
	crouched, sliding: bool,
	id:            Entity_ID,
	pos:           vec3,
	vel:           vec3,
	yaw:           f32,
	pitch:         f32,
	on_ground:     bool,
	dead:          bool,
	is_bot:        bool,
	health:        f32,
	mana:          f32,
	stamina:       f32,
	sprint_active: bool,
	team:          Team_ID,
	slow_ticks:    int,

	// What is in this entity's hand: the spell it is winding up and how far the
	// wind-up has come. This is the cast orb everyone else sees, so it is state
	// rather than an event -- a player who looks away and back must find the
	// same charge still building. A beam has no wind-up and reports a full
	// charge for as long as it is lit.
	channel_spell: Spell_ID,
	channel_frac:  f32,

	// Mid-swing with the pickaxe. Everyone else runs their own stroke clock
	// from the edge this makes, so one bit is the whole animation.
	vacuuming:     bool,
	mining: bool,

	// Ore carry: per-kind amounts. On the wire each kind is one u8 scaled by
	// CARRY_WIRE_SCALE, not a float: four bytes, not sixteen.
	carrying_ore: [ORE_COUNT]f32,
}

Snapshot_Projectile :: struct {
	id:       Projectile_ID,
	spell_id: Spell_ID,
	owner_id: Entity_ID,
	pos:      vec3,
	vel:      vec3,
	lifetime: f32,
	radius:   f32,
}

// A strike that landed recently. Strikes are instantaneous, so unlike a
// projectile there is no object whose disappearance the client can watch for;
// the server keeps each one in its snapshots for a few frames and the client
// deduplicates by `seq`, so one dropped packet does not lose the bolt.
Snapshot_Strike :: struct {
	seq:      u8,
	owner_id: Entity_ID,
	pos:      vec3,   // where it landed: the target's feet
}

// A beam being held this tick. It starts at its owner's eye, which the client
// already knows, so only the far end travels; arcs are named by entity so the
// client draws them to the bodies it is already interpolating.
Snapshot_Beam :: struct {
	owner_id:    Entity_ID,
	spell_id:    Spell_ID,  // which beam it is, so the client can colour it
	end:         vec3,
	hit:         bool,      // the far end is a body (player or minion), not the world
	chain_count: u8,
	chains:      [BEAM_MAX_CHAINS]Entity_ID,
	// Minion IDs for chains. 0 means chains[i] is a player, > 0 means minion.
	chain_minion_ids: [BEAM_MAX_CHAINS]Minion_ID,
}

// One line of the receiving client's combat log. Sent only to the entity it
// concerns, and replayed for as long as the server holds it, so a lost packet
// costs nothing: `seq` names the line, and a line the client already has is
// updated in place rather than repeated. That is also how a beam reads as a
// single tally counting up instead of sixty lines a second.
Snapshot_Combat_Event :: struct {
	seq:        u8,
	event_type: Combat_Event_Type,
	other_id:   Entity_ID,  // the victim for dealt/kill, the attacker for taken/death
	spell_id:   Spell_ID,
	damage:     u16,        // running total for this line, whole HP
}

// A Gust rune on the floor. Unlike a projectile the client does more than draw
// it: the owner's prediction launches off it, so the position is kept to the
// centimetre and `ridden` says whether the server has already thrown this
// client off it -- a rune only throws each body once.
Snapshot_Pad :: struct {
	id:     u8,
	team:   Team_ID,
	pos:    vec3,
	life:   f32,   // seconds left
	ridden: bool,  // by the client this snapshot is addressed to
}

// One lane minion. Everything a client needs to draw a body it can neither
// predict nor name: where it is, whose it is, what kind, and how hurt. No
// velocity -- at 3.6 m/s a snapshot is twelve centimetres, which the client
// smooths over rather than extrapolates, and guessing wrong about a body that
// stops dead to rebuild a tower looks worse than being a frame behind it.
Snapshot_Minion :: struct {
	id:    Minion_ID,
	kind:  Minion_Kind,
	team:  Team_ID,
	pos:   vec3,
	yaw:   f32,
	hp:    f32,   // 0..1
}

Server_Snapshot_Packet :: struct {
	tick_id:          u32,
	ack_input_tick:   u32,   // newest client input tick the server has applied
	// The receiving client's own hop timing, as of ack_input_tick. Nobody
	// else's: only the owner replays its inputs, and one byte here is fifteen
	// cheaper than one on every body.
	local_hop:        Hop_State,
	local_wallrun:    Wallrun_State,
	local_slide:      Slide_State,
	entity_count:     u8,
	entities:         [MAX_SNAPSHOT_ENTITIES]Snapshot_Entity,
	minion_count:     u8,
	minions:          [MAX_SNAPSHOT_MINIONS]Snapshot_Minion,
	projectile_count: u8,
	projectiles:      [MAX_SNAPSHOT_PROJECTILES]Snapshot_Projectile,
	strike_count:     u8,
	strikes:          [MAX_SNAPSHOT_STRIKES]Snapshot_Strike,
	beam_count:       u8,
	beams:            [MAX_SNAPSHOT_BEAMS]Snapshot_Beam,
	combat_event_count: u8,
	combat_events:      [MAX_SNAPSHOT_COMBAT_EVENTS]Snapshot_Combat_Event,
	tower_count:      u8,
	towers:           [MAX_SNAPSHOT_TOWERS]Snapshot_Tower_Nodes,
	pad_count:        u8,
	pads:             [MAX_SNAPSHOT_PADS]Snapshot_Pad,
}

// One rock, as of the packet's tick.
Snapshot_Rock :: struct {
	slot:   u8,
	gen:    u8,   // low byte of the rock's id: a new one means a different rock in the slot
	ore:    Ore_Kind,
	shape:  u8,
	held:   bool, // between a crusher's rolls
	radius: f32,
	pos:    vec3,
	rot:    Rock_Quat,
}

// The rocks have a packet of their own because the snapshot is full and they
// come in heaps. It is one packet for everybody: a rock flying past matters to
// whoever it flies past, and sorting ninety of them per client would cost more
// than sending them.
//
// `present` says which slots hold a rock at all, so one packet is enough to
// learn that a rock is gone. Records are only the rocks worth describing:
// everything moving, everything that stopped a moment ago, and a few of the
// sleepers in turn so someone who just joined has the lot within half a second.
Server_Rocks_Packet :: struct {
	tick_id: u32,
	present: [ROCKS_MASK_BYTES]u8,
	count:   u8,
	rocks:   [MAX_ORE_CHUNKS]Snapshot_Rock,
}

// Everyone in the match, whether or not they are in view. The same packet
// backs the name over a target's head and the scoreboard behind Tab.
Roster_Entry :: struct {
	id:     Entity_ID,
	team:   Team_ID,
	is_bot: bool,
	name:   Player_Name,
	stats:  Combat_Stats,
}

Server_Roster_Packet :: struct {
	count:   u8,
	entries: [MAX_ROSTER_ENTRIES]Roster_Entry,
}

// How a tower is doing, for the HUD and for node state catch-up.
Snapshot_Tower :: struct {
	intact:    f32,   // 0..1 of the original still standing
	node_hp:   [MAX_NODES_PER_TOWER]u8,  // quantized 0-255 for alive nodes, 0 for dead
}

// One dirty tower in a 30 Hz snapshot.
Snapshot_Tower_Nodes :: struct {
	tower_id:  Pylon_ID,
	node_hp:   [MAX_NODES_PER_TOWER]u8,
}

Server_GameState_Packet :: struct {
	match_state:  u8,
	match_result: u8,
	winner:       u8,
	// Four currencies per team: one ore per team plus gold. Whole units, so u16
	// on the wire.
	wallets:      [TEAM_COUNT][ORE_COUNT]u16,
	crusher_spin: [TEAM_COUNT]u8,  // how fast each team's rolls are turning, 255 flat out
	essence:      [TEAM_COUNT]f32,
	// The centre race. Once the golden pylon is flat, one team at a time has
	// a tower on the stump; `centre_share` is how much of it that team has
	// standing, and zero for everyone else.
	centre_open:  bool,
	centre_share: [TEAM_COUNT]u8,
	match_time:   f32,
	humans:       [TEAM_COUNT]u8,
	towers:       [MAX_PYLONS]Snapshot_Tower,
}

// ---------------------------------------------------------------------------
// Byte cursor helpers

Byte_Writer :: struct {
	buf: []u8,
	pos: int,
	ok:  bool,
}

bw_init :: proc(buf: []u8) -> Byte_Writer {
	return {buf = buf, pos = 0, ok = true}
}

bw_u8 :: proc(w: ^Byte_Writer, v: u8) {
	if w.pos + 1 > len(w.buf) { w.ok = false; return }
	w.buf[w.pos] = v
	w.pos += 1
}

bw_i8 :: proc(w: ^Byte_Writer, v: i8) { bw_u8(w, transmute(u8)v) }

bw_i16 :: proc(w: ^Byte_Writer, v: i16) {
	if w.pos + 2 > len(w.buf) { w.ok = false; return }
	vv := v
	mem.copy(&w.buf[w.pos], &vv, 2)
	w.pos += 2
}

bw_u16 :: proc(w: ^Byte_Writer, v: u16) {
	if w.pos + 2 > len(w.buf) { w.ok = false; return }
	vv := v
	mem.copy(&w.buf[w.pos], &vv, 2)
	w.pos += 2
}

bw_u32 :: proc(w: ^Byte_Writer, v: u32) {
	if w.pos + 4 > len(w.buf) { w.ok = false; return }
	vv := v
	mem.copy(&w.buf[w.pos], &vv, 4)
	w.pos += 4
}

bw_f32 :: proc(w: ^Byte_Writer, v: f32) {
	if w.pos + 4 > len(w.buf) { w.ok = false; return }
	vv := v
	mem.copy(&w.buf[w.pos], &vv, 4)
	w.pos += 4
}

bw_vec3 :: proc(w: ^Byte_Writer, v: vec3) {
	bw_f32(w, v.x); bw_f32(w, v.y); bw_f32(w, v.z)
}

bw_wallrun :: proc(w: ^Byte_Writer, v: Wallrun_State) {
	bw_u8(w, v.active ? 1 : 0)
	bw_u8(w, v.ticks); bw_u8(w, v.lock_ticks); bw_u8(w, v.grace_ticks)
	bw_f32(w, v.normal.x); bw_f32(w, v.normal.y)
	bw_f32(w, v.locked_normal.x); bw_f32(w, v.locked_normal.y)
	bw_f32(w, v.locked_plane)
	bw_u8(w,v.surface); bw_u32(w,v.locked_surfaces)
}

bw_slide :: proc(w: ^Byte_Writer, s: Slide_State) {
	flags:u8=0
	if s.active { flags|=1 }; if s.crouched { flags|=2 }
	if s.held { flags|=4 }; if s.was_grounded { flags|=8 }
	bw_u8(w,flags); bw_u8(w,s.ticks); bw_u8(w,s.cooldown)
}

br_slide :: proc(r: ^Byte_Reader) -> Slide_State {
	flags:=br_u8(r)
	return {active=flags&1!=0,crouched=flags&2!=0,held=flags&4!=0,was_grounded=flags&8!=0,ticks=br_u8(r),cooldown=br_u8(r)}
}

br_wallrun :: proc(r: ^Byte_Reader) -> (v: Wallrun_State) {
	v.active = br_u8(r) != 0
	v.ticks = br_u8(r); v.lock_ticks = br_u8(r); v.grace_ticks = br_u8(r)
	v.normal.x = br_f32(r); v.normal.y = br_f32(r)
	v.locked_normal.x = br_f32(r); v.locked_normal.y = br_f32(r)
	v.locked_plane = br_f32(r)
	v.surface=br_u8(r); v.locked_surfaces=br_u32(r)
	if int(v.surface)>WALLRUN_SURFACE_COUNT || v.locked_surfaces&~WALLRUN_SURFACE_BITS!=0 { r.ok=false }
	return
}

Byte_Reader :: struct {
	buf: []u8,
	pos: int,
	ok:  bool,
}

br_init :: proc(buf: []u8) -> Byte_Reader {
	return {buf = buf, pos = 0, ok = true}
}

br_u8 :: proc(r: ^Byte_Reader) -> u8 {
	if r.pos + 1 > len(r.buf) { r.ok = false; return 0 }
	v := r.buf[r.pos]
	r.pos += 1
	return v
}

br_i8 :: proc(r: ^Byte_Reader) -> i8 { return transmute(i8)br_u8(r) }

br_i16 :: proc(r: ^Byte_Reader) -> i16 {
	if r.pos + 2 > len(r.buf) { r.ok = false; return 0 }
	v: i16
	mem.copy(&v, &r.buf[r.pos], 2)
	r.pos += 2
	return v
}

br_u16 :: proc(r: ^Byte_Reader) -> u16 {
	if r.pos + 2 > len(r.buf) { r.ok = false; return 0 }
	v: u16
	mem.copy(&v, &r.buf[r.pos], 2)
	r.pos += 2
	return v
}

br_u32 :: proc(r: ^Byte_Reader) -> u32 {
	if r.pos + 4 > len(r.buf) { r.ok = false; return 0 }
	v: u32
	mem.copy(&v, &r.buf[r.pos], 4)
	r.pos += 4
	return v
}

br_f32 :: proc(r: ^Byte_Reader) -> f32 {
	if r.pos + 4 > len(r.buf) { r.ok = false; return 0 }
	v: f32
	mem.copy(&v, &r.buf[r.pos], 4)
	r.pos += 4
	return v
}

br_vec3 :: proc(r: ^Byte_Reader) -> vec3 {
	x := br_f32(r); y := br_f32(r); z := br_f32(r)
	return {x, y, z}
}

// Names go length-prefixed and are re-sanitized on the way in, because the
// bytes of a name reach a HUD on every machine in the match and the only thing
// standing between a hostile client and that HUD is this procedure.
bw_name :: proc(w: ^Byte_Writer, n: Player_Name) {
	count := min(int(n.len), MAX_PLAYER_NAME_LEN)
	bw_u8(w, u8(count))
	for i in 0..<count {
		bw_u8(w, n.text[i])
	}
}

br_name :: proc(r: ^Byte_Reader) -> Player_Name {
	out: Player_Name
	count := int(br_u8(r))
	if count > MAX_PLAYER_NAME_LEN {
		r.ok = false
		return {}
	}
	for i in 0..<count {
		c := br_u8(r)
		if c >= 32 && c < 127 {
			out.text[out.len] = c
			out.len += 1
		}
	}
	return out
}

// Quantization helpers (shared so client prediction sees exactly what the server sees)
ANGLE_QUANT :: f32(10000.0)

quant_angle :: proc(a: f32) -> i16 {
	v := math.round(wrap_angle(a) * ANGLE_QUANT)
	return i16(clampf(v, -32767, 32767))
}

dequant_angle :: proc(q: i16) -> f32 {
	return f32(q) / ANGLE_QUANT
}

quant_axis :: proc(v: f32) -> i8 {
	return i8(math.round(clampf(v, -1, 1) * 127))
}

dequant_axis :: proc(q: i8) -> f32 {
	return f32(q) / 127.0
}

quant_u8 :: proc(v: f32, scale: f32) -> u8 {
	return u8(clampf(math.round(v * scale), 0, 255))
}

quant_u16 :: proc(v: f32, scale: f32) -> u16 {
	return u16(clampf(math.round(v * scale), 0, 65535))
}

// Tenths of a point. Health and mana are whole points; stamina is predicted
// every tick, so a coarser step shows up as a hitch when a sprint ends.
STAMINA_WIRE_SCALE :: f32(10)

// A whole turn in one byte: 1.4 degrees a step. Far too coarse for a player's
// crosshair, exactly right for which way a minion is facing while it walks.
quant_turns_u8 :: proc(a: f32) -> u8 {
	turns := wrap_angle(a) / (2 * PI_F32) + 0.5
	return u8(clampf(math.round(turns * 255), 0, 255))
}

dequant_turns_u8 :: proc(q: u8) -> f32 {
	return (f32(q) / 255.0 - 0.5) * (2 * PI_F32)
}

// Effect positions to the centimetre in six bytes rather than twelve. The
// arena is ~75 m across, so +-327 m is not a limit anyone will find.
bw_pos_cm :: proc(w: ^Byte_Writer, v: vec3) {
	for k in 0..<3 {
		bw_i16(w, i16(clampf(math.round(v[k] * 100), -32767, 32767)))
	}
}

br_pos_cm :: proc(r: ^Byte_Reader) -> vec3 {
	x := f32(br_i16(r)) / 100.0
	y := f32(br_i16(r)) / 100.0
	z := f32(br_i16(r)) / 100.0
	return {x, y, z}
}

// Velocities in cm/s. The fastest thing in the game is a projectile at a few
// tens of m/s, so +-327 m/s is far past anything that can happen.
bw_vel_cm :: proc(w: ^Byte_Writer, v: vec3) {
	for k in 0..<3 {
		bw_i16(w, i16(clampf(math.round(v[k] * 100), -32767, 32767)))
	}
}

br_vel_cm :: proc(r: ^Byte_Reader) -> vec3 {
	x := f32(br_i16(r)) / 100.0
	y := f32(br_i16(r)) / 100.0
	z := f32(br_i16(r)) / 100.0
	return {x, y, z}
}

// Entity ids ride as one byte; anything past the table is nobody.
@(private = "file")
entity_id_from_wire :: proc(raw: u8) -> Entity_ID {
	id := Entity_ID(raw)
	return id < MAX_ENTITIES ? id : INVALID_ENTITY
}

// A hostile client can put any byte on the wire, and Spell_ID indexes an
// enumerated array, so anything that is not a real spell becomes .None here.
@(private = "file")
spell_id_from_wire :: proc(raw: u8) -> Spell_ID {
	id := Spell_ID(raw)
	return spell_valid(id) ? id : .None
}

@(private = "file")
team_from_wire :: proc(raw: u8) -> Team_ID {
	return raw <= u8(Team_ID.Spectator) ? Team_ID(raw) : .None
}

@(private = "file")
minion_kind_from_wire :: proc(raw: u8) -> Minion_Kind {
	return raw <= u8(Minion_Kind.Heavy) ? Minion_Kind(raw) : .Fodder
}

@(private = "file")
combat_event_type_from_wire :: proc(raw: u8) -> Combat_Event_Type {
	return raw <= u8(Combat_Event_Type.Death) ? Combat_Event_Type(raw) : .Damage_Dealt
}

// Round-trip an input through the wire representation. The client predicts
// with the result so its simulation matches the server bit-for-bit.
input_quantize :: proc(input: Input_State) -> Input_State {
	out := input
	out.move_fwd = dequant_axis(quant_axis(input.move_fwd))
	out.move_str = dequant_axis(quant_axis(input.move_str))
	out.yaw = dequant_angle(quant_angle(input.yaw))
	out.pitch = dequant_angle(quant_angle(clampf(input.pitch, -CAM_PITCH_MAX, CAM_PITCH_MAX)))
	return out
}

// NEXUS_PORT moves both ends off SERVER_PORT, so a second server can be run
// beside a live one without either noticing.
server_port_from_env :: proc() -> u16 {
	buf: [16]u8
	if v := host_env(buf[:], "NEXUS_PORT"); v != "" {
		if port, ok := strconv.parse_int(v); ok && port > 0 && port < 65536 {
			return u16(port)
		}
	}
	return SERVER_PORT
}

// ---------------------------------------------------------------------------
// Packets. The endpoint that carries them is the host's: UDP in
// host_native.odin, the page's transport in host_web.odin.

// What one network_receive found. Only Drained means there is nothing more to
// read: a loop that stopped at a Skip would leave everyone else's packets
// waiting behind one bad datagram.
Receive_Result :: enum u8 {
	Data,
	Skip,
	Drained,
}

// Peek at header
packet_header :: proc(buffer: []u8) -> (ptype: Packet_Type, ok: bool) {
	if len(buffer) < 2 || buffer[0] != PROTOCOL_VERSION {
		return .Invalid, false
	}
	return Packet_Type(buffer[1]), true
}

@(private = "file")
write_header :: proc(w: ^Byte_Writer, ptype: Packet_Type) {
	bw_u8(w, PROTOCOL_VERSION)
	bw_u8(w, u8(ptype))
}

@(private = "file")
read_header :: proc(r: ^Byte_Reader, expect: Packet_Type) -> bool {
	if br_u8(r) != PROTOCOL_VERSION {
		return false
	}
	return Packet_Type(br_u8(r)) == expect && r.ok
}

// ---------------------------------------------------------------------------
// Client → Server

// A Lobby is the longest thing the server says to someone it has not seated,
// and every request it answers that way is padded to at least its size.
SERVER_LOBBY_BYTES     :: 2 + 2 * TEAM_COUNT + 1 + 1 + 4
JOIN_REQUEST_MIN_BYTES :: SERVER_LOBBY_BYTES

@(private = "file")
pad_join_request :: proc(w: ^Byte_Writer) {
	for w.ok && w.pos < JOIN_REQUEST_MIN_BYTES {
		bw_u8(w, 0)
	}
}

serialize_client_hello :: proc(buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Client_Hello)
	pad_join_request(&w)
	return w.ok ? w.pos : 0
}

deserialize_client_hello :: proc(buffer: []u8) -> (ok: bool) {
	r := br_init(buffer)
	return read_header(&r, .Client_Hello) && len(buffer) >= JOIN_REQUEST_MIN_BYTES
}

// Header only. Telling the server we are going frees the slot and the body on
// the tick it lands, instead of leaving the wisp standing in the lane until
// CLIENT_TIMEOUT_SEC runs out. Mid-fight the server keeps the body anyway
// (server_kill_claim_live), so a leave never dodges a death.
serialize_client_leave :: proc(buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Client_Leave)
	return w.ok ? w.pos : 0
}

serialize_client_join :: proc(packet: ^Client_Join_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Client_Join)
	bw_u32(&w, packet.token)
	bw_u8(&w, u8(packet.team))
	bw_name(&w, packet.name)
	pad_join_request(&w)
	return w.ok ? w.pos : 0
}

deserialize_client_join :: proc(buffer: []u8) -> (packet: Client_Join_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Client_Join) || len(buffer) < JOIN_REQUEST_MIN_BYTES {
		return {}, false
	}
	packet.token = br_u32(&r)
	packet.team = team_from_wire(br_u8(&r))
	packet.name = br_name(&r)
	return packet, r.ok
}

@(private = "file")
input_flags :: proc(input: Input_State) -> u8 {
	f: u8 = 0
	if input.jump     { f |= 1 }
	if input.sprint   { f |= 2 }
	if input.aim_lock { f |= 4 }
	if input.drop     { f |= 8 }
	if input.crouch   { f |= 16 }
	if input.vacuum   { f |= 32 }
	if input.has_view { f |= 64 }
	return f
}

serialize_client_input :: proc(packet: ^Client_Input_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Client_Input)
	bw_u32(&w, packet.newest_tick)
	count := min(int(packet.count), INPUT_REDUNDANCY)
	bw_u8(&w, u8(count))
	for i in 0..<count {
		in_ := packet.inputs[i]
		bw_i8(&w, quant_axis(in_.move_fwd))
		bw_i8(&w, quant_axis(in_.move_str))
		bw_u8(&w, input_flags(in_))
		bw_i16(&w, quant_angle(in_.yaw))
		bw_i16(&w, quant_angle(in_.pitch))
		bw_u8(&w, u8(in_.charge_spell))
		bw_u8(&w, u8(in_.cast_spell))
		bw_u8(&w, u8(in_.target_id))
		bw_u16(&w, u16(in_.view_tick))
	}
	return w.ok ? w.pos : 0
}

deserialize_client_input :: proc(buffer: []u8) -> (packet: Client_Input_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Client_Input) {
		return {}, false
	}
	packet.newest_tick = br_u32(&r)
	count := min(int(br_u8(&r)), INPUT_REDUNDANCY)
	packet.count = u8(count)
	for i in 0..<count {
		in_: Input_State
		in_.move_fwd = dequant_axis(br_i8(&r))
		in_.move_str = dequant_axis(br_i8(&r))
		flags := br_u8(&r)
		in_.jump = flags & 1 != 0
		in_.sprint = flags & 2 != 0
		in_.aim_lock = flags & 4 != 0
		in_.drop = flags & 8 != 0
		in_.crouch = flags & 16 != 0
		in_.vacuum = flags & 32 != 0
		in_.has_view = flags & 64 != 0
		in_.yaw = dequant_angle(br_i16(&r))
		in_.pitch = dequant_angle(br_i16(&r))
		in_.charge_spell = spell_id_from_wire(br_u8(&r))
		in_.cast_spell = spell_id_from_wire(br_u8(&r))
		in_.target_id = entity_id_from_wire(br_u8(&r))
		in_.view_tick = View_Tick(br_u16(&r))
		packet.inputs[i] = in_
	}
	return packet, r.ok
}

// ---------------------------------------------------------------------------
// Server → Client

serialize_server_lobby :: proc(packet: ^Server_Lobby_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_Lobby)
	for i in 0..<TEAM_COUNT { bw_u8(&w, packet.humans[i]) }
	for i in 0..<TEAM_COUNT { bw_u8(&w, packet.bots[i]) }
	bw_u8(&w, packet.team_size)
	bw_u8(&w, u8(packet.reject))
	bw_u32(&w, packet.token)
	return w.ok ? w.pos : 0
}

deserialize_server_lobby :: proc(buffer: []u8) -> (packet: Server_Lobby_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_Lobby) {
		return {}, false
	}
	for i in 0..<TEAM_COUNT { packet.humans[i] = br_u8(&r) }
	for i in 0..<TEAM_COUNT { packet.bots[i] = br_u8(&r) }
	packet.team_size = br_u8(&r)
	packet.reject = Lobby_Reject(br_u8(&r))
	packet.token = br_u32(&r)
	return packet, r.ok
}

serialize_server_welcome :: proc(packet: ^Server_Welcome_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_Welcome)
	bw_u8(&w, u8(packet.your_entity_id))
	bw_u8(&w, u8(packet.team))
	return w.ok ? w.pos : 0
}

deserialize_server_welcome :: proc(buffer: []u8) -> (packet: Server_Welcome_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_Welcome) {
		return {}, false
	}
	packet.your_entity_id = Entity_ID(br_u8(&r))
	packet.team = team_from_wire(br_u8(&r))
	return packet, r.ok
}

// The worst case has to stay under MAX_PACKET_SIZE: the writer refuses an
// oversized packet and the client simply stops hearing from us in exactly the
// crowded fight where it matters most. Spelling the budget out as constants
// rather than a comment means adding a field to a snapshot record breaks the
// build here instead of breaking the game at sixteen players.
WALLRUN_WIRE_BYTES :: 29 // active/timers, XY normals, plane, contact id and solid/ore lock mask
HOP_WIRE_BYTES :: 2 // packed timing/held key, then spent air jumps
SLIDE_WIRE_BYTES :: 3 // stance/edge flags, duration and boost cooldown
SNAPSHOT_HEADER_BYTES :: 2 + 4 + 4 + HOP_WIRE_BYTES + WALLRUN_WIRE_BYTES + SLIDE_WIRE_BYTES + 8
SNAPSHOT_ENTITY_BYTES :: 1 + 12 + 12 + 2 + 2 + 1 + 2 + 2 + 2 + 1 + 1 + 2 + 4
                                          // id, pos, vel, yaw, pitch, flags, hp u16, mana u16, stam u16, team, slow, cast, carry[4] u8
// Projectiles used to carry full f32 position and velocity, which they never
// needed: the server owns them outright and nobody reconciles a prediction
// against one. Centimetres and cm/s inside the arena are visually identical and
// the fourteen bytes each one gives back are what pay for the pylon records
// below. Entity position stays f32 -- that one *is* reconciled, and a
// centimetre of quantization there shows up as jitter under the player's feet.
SNAPSHOT_PROJECTILE_BYTES :: 2 + 1 + 1 + 6 + 6 + 1 + 1
SNAPSHOT_STRIKE_BYTES :: 1 + 1 + 6
SNAPSHOT_BEAM_BYTES   :: 1 + 1 + 6 + 1 + BEAM_MAX_CHAINS + BEAM_MAX_CHAINS * 2
SNAPSHOT_EVENT_BYTES  :: 1 + 1 + 1 + 1 + 2
// pylon id + quantized node hp array (1 byte per node, 0=dead)
SNAPSHOT_TOWER_NODE_BYTES :: 1 + MAX_NODES_PER_TOWER  // 1 + 32 = 33 bytes
// id, kind+team, pos, yaw, health
SNAPSHOT_MINION_BYTES :: 2 + 1 + 6 + 1 + 1
// id, team+ridden, pos, life
SNAPSHOT_PAD_BYTES    :: 1 + 1 + 6 + 1

SNAPSHOT_WORST_BYTES ::
	SNAPSHOT_HEADER_BYTES +
	MAX_SNAPSHOT_ENTITIES * SNAPSHOT_ENTITY_BYTES +
	MAX_SNAPSHOT_MINIONS * SNAPSHOT_MINION_BYTES +
	MAX_SNAPSHOT_PROJECTILES * SNAPSHOT_PROJECTILE_BYTES +
	MAX_SNAPSHOT_STRIKES * SNAPSHOT_STRIKE_BYTES +
	MAX_SNAPSHOT_BEAMS * SNAPSHOT_BEAM_BYTES +
	MAX_SNAPSHOT_COMBAT_EVENTS * SNAPSHOT_EVENT_BYTES +
	MAX_SNAPSHOT_TOWERS * SNAPSHOT_TOWER_NODE_BYTES +
	MAX_SNAPSHOT_PADS * SNAPSHOT_PAD_BYTES

#assert(SNAPSHOT_WORST_BYTES <= MAX_PACKET_SIZE)

GAMESTATE_TOWER_NODE_BYTES :: 1 + MAX_NODES_PER_TOWER  // intact + node hp array
GAMESTATE_WORST_BYTES ::
	2 + 3 + TEAM_COUNT * 4 + 1 + TEAM_COUNT + 4 + TEAM_COUNT +
	TEAM_COUNT * ORE_COUNT * 2 + TEAM_COUNT +
	MAX_PYLONS * GAMESTATE_TOWER_NODE_BYTES

#assert(GAMESTATE_WORST_BYTES <= MAX_PACKET_SIZE)

ROCKS_MASK_BYTES  :: (MAX_ORE_CHUNKS + 7) / 8
// slot, generation, ore + shape + flags, radius, position, rotation
ROCK_RECORD_BYTES :: 1 + 1 + 1 + 1 + 6 + 4
ROCKS_WORST_BYTES :: 2 + 4 + ROCKS_MASK_BYTES + 1 + MAX_ORE_CHUNKS * ROCK_RECORD_BYTES

#assert(ROCKS_WORST_BYTES <= MAX_PACKET_SIZE)

// id, team, bot flag, kills, deaths, damage dealt, damage taken, length-prefixed name
ROSTER_ENTRY_BYTES :: 1 + 1 + 1 + 1 + 1 + 2 + 2 + 1 + MAX_PLAYER_NAME_LEN
ROSTER_WORST_BYTES :: 2 + 1 + MAX_ROSTER_ENTRIES * ROSTER_ENTRY_BYTES

#assert(ROSTER_WORST_BYTES <= MAX_PACKET_SIZE)

// The combat events cost one body out of the nearest twenty-two. That is the
// whole price of the feature, because names and the scoreline went into the
// roster packet instead of in here.
//
// Look angles ride as the same i16 an input is quantized to rather than as
// floats. That is lossless here -- the server's yaw and pitch come from a
// quantized input in the first place, so the client reconciles against exactly
// the numbers it predicted with -- and the four bytes it frees pay for the cast
// orb without costing anyone a body they could otherwise see.
serialize_server_snapshot :: proc(packet: ^Server_Snapshot_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_Snapshot)
	bw_u32(&w, packet.tick_id)
	bw_u32(&w, packet.ack_input_tick)
	bw_u8(&w, hop_timing_pack(packet.local_hop))
	bw_u8(&w, packet.local_hop.air_jumps_used)
	bw_wallrun(&w, packet.local_wallrun)
	bw_slide(&w, packet.local_slide)

	ecount := min(int(packet.entity_count), MAX_SNAPSHOT_ENTITIES)
	bw_u8(&w, u8(ecount))
	for i in 0..<ecount {
		e := &packet.entities[i]
		bw_u8(&w, u8(e.id))
		bw_vec3(&w, e.pos)
		bw_vec3(&w, e.vel)
		bw_i16(&w, quant_angle(e.yaw))
		bw_i16(&w, quant_angle(e.pitch))
		flags: u8 = 0
		if e.on_ground     { flags |= 1 }
		if e.dead          { flags |= 2 }
		if e.is_bot        { flags |= 4 }
		if e.sprint_active { flags |= 8 }
		if e.crouched      { flags |= 16 }
		if e.sliding       { flags |= 32 }
		if e.mining        { flags |= 64 }
		if e.vacuuming     { flags |= 128 }
		bw_u8(&w, flags)
		bw_u16(&w, quant_u16(e.health, 1))
		bw_u16(&w, quant_u16(e.mana, 1))
		bw_u16(&w, quant_u16(e.stamina, STAMINA_WIRE_SCALE))
		bw_u8(&w, u8(e.team))
		bw_u8(&w, u8(clamp(e.slow_ticks, 0, 255)))
		bw_u8(&w, u8(e.channel_spell))
		bw_u8(&w, quant_u8(e.channel_frac, 255))
		for k in 0..<ORE_COUNT {
			bw_u8(&w, quant_u8(e.carrying_ore[k], CARRY_WIRE_SCALE))
		}
	}

	// A minion costs eleven bytes against a player's forty-four. Position drops to
	// centimetres and the facing to one-and-a-half degrees, because nothing
	// about a lane body is reconciled: the client draws where the server said
	// it was and never has to agree with itself about where it will be.
	mcount := min(int(packet.minion_count), MAX_SNAPSHOT_MINIONS)
	bw_u8(&w, u8(mcount))
	for i in 0..<mcount {
		m := &packet.minions[i]
		bw_u16(&w, u16(m.id))
		bw_u8(&w, (u8(m.kind) & 0x0F) | (u8(m.team) << 4))
		bw_pos_cm(&w, m.pos)
		bw_u8(&w, quant_turns_u8(m.yaw))
		bw_u8(&w, quant_u8(m.hp, 255))
	}

	pcount := min(int(packet.projectile_count), MAX_SNAPSHOT_PROJECTILES)
	bw_u8(&w, u8(pcount))
	for i in 0..<pcount {
		p := &packet.projectiles[i]
		bw_u16(&w, u16(p.id))
		bw_u8(&w, u8(p.spell_id))
		bw_u8(&w, u8(p.owner_id))
		bw_pos_cm(&w, p.pos)
		bw_vel_cm(&w, p.vel)
		bw_u8(&w, quant_u8(p.lifetime, 20))   // 0.05 s resolution, max 12.75 s
		bw_u8(&w, quant_u8(p.radius, 100))    // cm
	}

	scount := min(int(packet.strike_count), MAX_SNAPSHOT_STRIKES)
	bw_u8(&w, u8(scount))
	for i in 0..<scount {
		s := &packet.strikes[i]
		bw_u8(&w, s.seq)
		bw_u8(&w, u8(s.owner_id))
		bw_pos_cm(&w, s.pos)
	}

	bcount := min(int(packet.beam_count), MAX_SNAPSHOT_BEAMS)
	bw_u8(&w, u8(bcount))
	for i in 0..<bcount {
		b := &packet.beams[i]
		bw_u8(&w, u8(b.owner_id))
		bw_u8(&w, u8(b.spell_id))
		bw_pos_cm(&w, b.end)
		chains := min(int(b.chain_count), BEAM_MAX_CHAINS)
		flags := u8(chains) << 1
		if b.hit { flags |= 1 }
		bw_u8(&w, flags)
		for j in 0..<BEAM_MAX_CHAINS {
			bw_u8(&w, j < chains ? u8(b.chains[j]) : 0)
		}
		for j in 0..<BEAM_MAX_CHAINS {
			bw_u16(&w, b.chain_minion_ids[j])
		}
	}

	ccount := min(int(packet.combat_event_count), MAX_SNAPSHOT_COMBAT_EVENTS)
	bw_u8(&w, u8(ccount))
	for i in 0..<ccount {
		c := &packet.combat_events[i]
		bw_u8(&w, c.seq)
		bw_u8(&w, u8(c.event_type))
		bw_u8(&w, u8(c.other_id))
		bw_u8(&w, u8(c.spell_id))
		bw_u16(&w, c.damage)
	}

	// Dirty tower nodes, at most two per snapshot so nodes update at 30 Hz.
	tcount := min(int(packet.tower_count), MAX_SNAPSHOT_TOWERS)
	bw_u8(&w, u8(tcount))
	for i in 0..<tcount {
		t := &packet.towers[i]
		bw_u8(&w, u8(t.tower_id))
		for k in 0..<MAX_NODES_PER_TOWER {
			bw_u8(&w, t.node_hp[k])
		}
	}

	gcount := min(int(packet.pad_count), MAX_SNAPSHOT_PADS)
	bw_u8(&w, u8(gcount))
	for i in 0..<gcount {
		g := &packet.pads[i]
		bw_u8(&w, g.id)
		tag := u8(g.team) & 0x7F
		if g.ridden { tag |= 0x80 }
		bw_u8(&w, tag)
		bw_pos_cm(&w, g.pos)
		bw_u8(&w, quant_u8(g.life, 20))   // 0.05 s resolution
	}
	return w.ok ? w.pos : 0
}

deserialize_server_snapshot :: proc(buffer: []u8) -> (packet: Server_Snapshot_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_Snapshot) {
		return {}, false
	}
	packet.tick_id = br_u32(&r)
	packet.ack_input_tick = br_u32(&r)
	packet.local_hop = hop_timing_unpack(br_u8(&r))
	packet.local_hop.air_jumps_used = br_u8(&r)
	packet.local_wallrun = br_wallrun(&r)
	packet.local_slide = br_slide(&r)

	ecount := min(int(br_u8(&r)), MAX_SNAPSHOT_ENTITIES)
	for i in 0..<ecount {
		e := &packet.entities[i]
		e.id = Entity_ID(br_u8(&r))
		e.pos = br_vec3(&r)
		e.vel = br_vec3(&r)
		e.yaw = dequant_angle(br_i16(&r))
		e.pitch = dequant_angle(br_i16(&r))
		flags := br_u8(&r)
		e.on_ground = flags & 1 != 0
		e.dead = flags & 2 != 0
		e.is_bot = flags & 4 != 0
		e.sprint_active = flags & 8 != 0
		e.crouched = flags & 16 != 0
		e.sliding = flags & 32 != 0
		e.mining = flags & 64 != 0
		e.vacuuming = flags & 128 != 0
		e.health = f32(br_u16(&r))
		e.mana = f32(br_u16(&r))
		e.stamina = f32(br_u16(&r)) / STAMINA_WIRE_SCALE
		e.team = Team_ID(br_u8(&r))
		e.slow_ticks = int(br_u8(&r))
		e.channel_spell = spell_id_from_wire(br_u8(&r))
		e.channel_frac = f32(br_u8(&r)) / 255.0
		for k in 0..<ORE_COUNT {
			e.carrying_ore[k] = f32(br_u8(&r)) / CARRY_WIRE_SCALE
		}
		if !r.ok {
			return {}, false
		}
	}
	packet.entity_count = u8(ecount)

	mcount := min(int(br_u8(&r)), MAX_SNAPSHOT_MINIONS)
	for i in 0..<mcount {
		m := &packet.minions[i]
		m.id = Minion_ID(br_u16(&r))
		tag := br_u8(&r)
		m.kind = minion_kind_from_wire(tag & 0x0F)
		m.team = team_from_wire(tag >> 4)
		m.pos = br_pos_cm(&r)
		m.yaw = dequant_turns_u8(br_u8(&r))
		m.hp = f32(br_u8(&r)) / 255.0
		if !r.ok {
			return {}, false
		}
	}
	packet.minion_count = u8(mcount)

	pcount := min(int(br_u8(&r)), MAX_SNAPSHOT_PROJECTILES)
	for i in 0..<pcount {
		p := &packet.projectiles[i]
		p.id = Projectile_ID(br_u16(&r))
		p.spell_id = Spell_ID(br_u8(&r))
		if !spell_valid(p.spell_id) {
			// Never let a wire byte index the spell table out of range.
			p.spell_id = .None
		}
		p.owner_id = Entity_ID(br_u8(&r))
		p.pos = br_pos_cm(&r)
		p.vel = br_vel_cm(&r)
		p.lifetime = f32(br_u8(&r)) / 20.0
		p.radius = f32(br_u8(&r)) / 100.0
		if !r.ok {
			return {}, false
		}
	}
	packet.projectile_count = u8(pcount)

	scount := min(int(br_u8(&r)), MAX_SNAPSHOT_STRIKES)
	for i in 0..<scount {
		s := &packet.strikes[i]
		s.seq = br_u8(&r)
		s.owner_id = entity_id_from_wire(br_u8(&r))
		s.pos = br_pos_cm(&r)
		if !r.ok {
			return {}, false
		}
	}
	packet.strike_count = u8(scount)

	bcount := min(int(br_u8(&r)), MAX_SNAPSHOT_BEAMS)
	for i in 0..<bcount {
		b := &packet.beams[i]
		b.owner_id = entity_id_from_wire(br_u8(&r))
		b.spell_id = spell_id_from_wire(br_u8(&r))
		b.end = br_pos_cm(&r)
		flags := br_u8(&r)
		b.hit = flags & 1 != 0
		b.chain_count = min(flags >> 1, BEAM_MAX_CHAINS)
		for j in 0..<BEAM_MAX_CHAINS {
			b.chains[j] = entity_id_from_wire(br_u8(&r))
		}
		for j in 0..<BEAM_MAX_CHAINS {
			b.chain_minion_ids[j] = Minion_ID(br_u16(&r))
		}
		if !r.ok {
			return {}, false
		}
	}
	packet.beam_count = u8(bcount)

	ccount := min(int(br_u8(&r)), MAX_SNAPSHOT_COMBAT_EVENTS)
	for i in 0..<ccount {
		c := &packet.combat_events[i]
		c.seq = br_u8(&r)
		c.event_type = combat_event_type_from_wire(br_u8(&r))
		c.other_id = entity_id_from_wire(br_u8(&r))
		c.spell_id = spell_id_from_wire(br_u8(&r))
		c.damage = br_u16(&r)
		if !r.ok {
			return {}, false
		}
	}
	packet.combat_event_count = u8(ccount)

	tcount := min(int(br_u8(&r)), MAX_SNAPSHOT_TOWERS)
	for i in 0..<tcount {
		t := &packet.towers[i]
		tid := br_u8(&r)
		if tid >= MAX_PYLONS {
			tid = 0
		}
		t.tower_id = Pylon_ID(tid)
		for k in 0..<MAX_NODES_PER_TOWER {
			t.node_hp[k] = br_u8(&r)
		}
		if !r.ok {
			return {}, false
		}
	}
	packet.tower_count = u8(tcount)

	gcount := min(int(br_u8(&r)), MAX_SNAPSHOT_PADS)
	for i in 0..<gcount {
		g := &packet.pads[i]
		g.id = br_u8(&r)
		tag := br_u8(&r)
		g.ridden = tag & 0x80 != 0
		g.team = team_from_wire(tag & 0x7F)
		g.pos = br_pos_cm(&r)
		g.life = f32(br_u8(&r)) / 20.0
		if !r.ok {
			return {}, false
		}
	}
	packet.pad_count = u8(gcount)
	return packet, r.ok
}

// Packed timing byte: four ground bits, three buffer bits and the held key.
// The air-jump budget follows separately in the owner snapshot.
hop_timing_pack :: proc(h: Hop_State) -> u8 {
	b := min(h.ground_ticks, 15) | (min(h.buffer_ticks, 7) << 4)
	if h.jump_held {
		b |= 0x80
	}
	return b
}

hop_timing_unpack :: proc(b: u8) -> Hop_State {
	return Hop_State{
		jump_held    = b & 0x80 != 0,
		buffer_ticks = (b >> 4) & 0x07,
		ground_ticks = b & 0x0F,
	}
}

serialize_server_roster :: proc(packet: ^Server_Roster_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_Roster)
	count := min(int(packet.count), MAX_ROSTER_ENTRIES)
	bw_u8(&w, u8(count))
	for i in 0..<count {
		e := &packet.entries[i]
		bw_u8(&w, u8(e.id))
		bw_u8(&w, u8(e.team))
		bw_u8(&w, e.is_bot ? 1 : 0)
		bw_u8(&w, u8(min(e.stats.kills, 255)))
		bw_u8(&w, u8(min(e.stats.deaths, 255)))
		bw_u16(&w, u16(clampf(e.stats.damage_dealt, 0, 65535)))
		bw_u16(&w, u16(clampf(e.stats.damage_taken, 0, 65535)))
		bw_name(&w, e.name)
	}
	return w.ok ? w.pos : 0
}

deserialize_server_roster :: proc(buffer: []u8) -> (packet: Server_Roster_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_Roster) {
		return {}, false
	}
	count := min(int(br_u8(&r)), MAX_ROSTER_ENTRIES)
	for i in 0..<count {
		e := &packet.entries[i]
		e.id = entity_id_from_wire(br_u8(&r))
		e.team = team_from_wire(br_u8(&r))
		e.is_bot = br_u8(&r) != 0
		e.stats.kills = u16(br_u8(&r))
		e.stats.deaths = u16(br_u8(&r))
		e.stats.damage_dealt = f32(br_u16(&r))
		e.stats.damage_taken = f32(br_u16(&r))
		e.name = br_name(&r)
		if !r.ok {
			return {}, false
		}
	}
	packet.count = u8(count)
	return packet, r.ok
}

serialize_server_gamestate :: proc(packet: ^Server_GameState_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_GameState)
	bw_u8(&w, packet.match_state)
	bw_u8(&w, packet.match_result)
	bw_u8(&w, packet.winner)
	for i in 0..<TEAM_COUNT { bw_f32(&w, packet.essence[i]) }
	bw_u8(&w, packet.centre_open ? 1 : 0)
	for i in 0..<TEAM_COUNT { bw_u8(&w, packet.centre_share[i]) }
	bw_f32(&w, packet.match_time)
	for i in 0..<TEAM_COUNT { bw_u8(&w, packet.humans[i]) }
	for i in 0..<TEAM_COUNT {
		for k in 0..<ORE_COUNT { bw_u16(&w, packet.wallets[i][k]) }
	}
	for i in 0..<TEAM_COUNT { bw_u8(&w, packet.crusher_spin[i]) }
	for i in 0..<MAX_PYLONS {
		t := &packet.towers[i]
		bw_u8(&w, quant_u8(t.intact, 255))
		for k in 0..<MAX_NODES_PER_TOWER {
			bw_u8(&w, t.node_hp[k])
		}
	}
	return w.ok ? w.pos : 0
}

deserialize_server_gamestate :: proc(buffer: []u8) -> (packet: Server_GameState_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_GameState) {
		return {}, false
	}
	packet.match_state = br_u8(&r)
	packet.match_result = br_u8(&r)
	packet.winner = br_u8(&r)
	for i in 0..<TEAM_COUNT { packet.essence[i] = br_f32(&r) }
	packet.centre_open = br_u8(&r) != 0
	for i in 0..<TEAM_COUNT { packet.centre_share[i] = br_u8(&r) }
	packet.match_time = br_f32(&r)
	for i in 0..<TEAM_COUNT { packet.humans[i] = br_u8(&r) }
	for i in 0..<TEAM_COUNT {
		for k in 0..<ORE_COUNT { packet.wallets[i][k] = br_u16(&r) }
	}
	for i in 0..<TEAM_COUNT { packet.crusher_spin[i] = br_u8(&r) }
	for i in 0..<MAX_PYLONS {
		t := &packet.towers[i]
		t.intact = f32(br_u8(&r)) / 255.0
		for k in 0..<MAX_NODES_PER_TOWER {
			t.node_hp[k] = br_u8(&r)
		}
	}
	return packet, r.ok
}

// A rotation in 32 bits: drop the largest of the four numbers, since the other
// three give it back, and say which one it was. Ten bits each for the rest is
// about a fifth of a degree.
rock_quat_pack :: proc(q: Rock_Quat) -> u32 {
	big := 0
	for i in 1 ..< 4 {
		if abs(q[i]) > abs(q[big]) {
			big = i
		}
	}
	s := f32(q[big] < 0 ? -1 : 1)
	out := u32(big)
	for i in 0 ..< 4 {
		if i != big {
			v := clampf(q[i] * s * math.SQRT_TWO, -1, 1)
			out = (out << 10) | u32(math.round((v * 0.5 + 0.5) * 1023))
		}
	}
	return out
}

rock_quat_unpack :: proc(v: u32) -> Rock_Quat {
	big := int(v >> 30)
	q: Rock_Quat
	shift := u32(20)
	rest := f32(1)
	for i in 0 ..< 4 {
		if i != big {
			c := (f32((v >> shift) & 1023) / 1023 * 2 - 1) / math.SQRT_TWO
			q[i] = c
			rest -= c * c
			shift -= 10
		}
	}
	q[big] = math.sqrt(max(rest, 0))
	return rock_quat_norm(q)
}

serialize_server_rocks :: proc(packet: ^Server_Rocks_Packet, buffer: []u8) -> int {
	w := bw_init(buffer)
	write_header(&w, .Server_Rocks)
	bw_u32(&w, packet.tick_id)
	for b in packet.present { bw_u8(&w, b) }
	count := min(int(packet.count), MAX_ORE_CHUNKS)
	bw_u8(&w, u8(count))
	for i in 0..<count {
		k := &packet.rocks[i]
		bw_u8(&w, k.slot)
		bw_u8(&w, k.gen)
		bw_u8(&w, (u8(k.ore) & 0x0F) | ((k.shape & 3) << 4) | (k.held ? 0x80 : 0))
		bw_u8(&w, quant_u8(k.radius, 200))
		bw_pos_cm(&w, k.pos)
		bw_u32(&w, rock_quat_pack(k.rot))
	}
	return w.ok ? w.pos : 0
}

deserialize_server_rocks :: proc(buffer: []u8) -> (packet: Server_Rocks_Packet, ok: bool) {
	r := br_init(buffer)
	if !read_header(&r, .Server_Rocks) {
		return {}, false
	}
	packet.tick_id = br_u32(&r)
	for &b in packet.present { b = br_u8(&r) }
	count := min(int(br_u8(&r)), MAX_ORE_CHUNKS)
	for i in 0..<count {
		k := &packet.rocks[i]
		k.slot = br_u8(&r)
		k.gen = br_u8(&r)
		tag := br_u8(&r)
		k.ore = ore_from_wire(tag & 0x0F)
		k.shape = (tag >> 4) & 3
		k.held = tag & 0x80 != 0
		k.radius = f32(br_u8(&r)) / 200
		k.pos = br_pos_cm(&r)
		k.rot = rock_quat_unpack(br_u32(&r))
		if !r.ok || int(k.slot) >= MAX_ORE_CHUNKS {
			return {}, false
		}
	}
	packet.count = u8(count)
	return packet, r.ok
}
