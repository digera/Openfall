package main

// The crusher: where ore turns into minions.
//
// One stands in the back corner of each base. Rocks are shot into the hopper on
// top, two toothed rolls take them one at a time, and every
// WAVE_ORE_COST of a colour that goes through sends a minion out of the front
// there and then. Nothing is banked by standing somewhere: if the rolls are not
// turning, the team is not being paid.
//
// This file is the shape of it and where it stands, for the server to collide
// with and the client to draw. The working part is src/server/rock_crusher.odin.

// Local frame: x points out of the front, towards the lane; y across; z up
// from the floor. CRUSHER_* in shaders/scene.glsl draws to the same numbers.
CRUSHER_R          :: f32(122.4)  // distance of its middle from the map's
CRUSHER_HALF       :: f32(1.45)   // half its width, both ways
CRUSHER_RIM_Z      :: f32(2.00)   // top of the hopper at the front
CRUSHER_THROAT_Z   :: f32(1.25)   // where the hopper has narrowed to the rolls
CRUSHER_THROAT     :: f32(0.55)   // half its width there
CRUSHER_ROLL_Z     :: f32(0.95)   // axle height
CRUSHER_ROLL_Y     :: f32(0.52)   // axle distance either side of the middle; they run front to back
CRUSHER_ROLL_R     :: f32(0.40)
// A ramp climbs from the back rim into the corner of the base, so a shot that
// goes long lands on it and slides back in: over the front rim is all a player
// has to manage. The sides stand up a little too, so a rock that lands badly
// rolls in rather than off the edge.
CRUSHER_RAMP_RUN   :: f32(1.8)
CRUSHER_RAMP_RISE  :: f32(2.6)
CRUSHER_CHEEK_H    :: f32(0.6)

// Ore a second through the rolls. This is the brake on the whole economy: it
// is what one team can turn into minions however much rock it hauls, and it is
// slow enough to watch. An ordinary rock takes about three seconds to go down.
CRUSHER_RATE       :: f32(2.5)
CRUSHER_ROLL_SPEED :: f32(2.6)    // rad/s with the rolls at full tilt

// A gold heavy is built as soon as there is this much in the hopper's account
// and the last one is dead. More gold than this is a bigger body.
CRUSHER_HEAVY_GOLD :: f32(45.0)
// With the team at its minion cap and every one of them busy there is nowhere
// to put another, so once this much of a colour is owed the rolls leave that
// colour alone rather than eat it for nothing.
CRUSHER_OWED_MAX   :: f32(20.0)

crusher_position :: proc(team: Team_ID) -> vec3 {
	if team_index(team) < 0 {
		return {0, 0, WORLD_FLOOR_Z}
	}
	p := team_dir(team) * CRUSHER_R
	p.z = WORLD_FLOOR_Z
	return p
}

// Local to world and back. The front faces the middle of the map.
crusher_to_world :: proc(team: Team_ID, l: vec3) -> vec3 {
	f := -team_dir(team)
	return crusher_position(team) + vec3{f.x * l.x - f.y * l.y, f.y * l.x + f.x * l.y, l.z}
}

crusher_to_local :: proc(team: Team_ID, p: vec3) -> vec3 {
	f := -team_dir(team)
	d := p - crusher_position(team)
	return {f.x * d.x + f.y * d.y, -f.y * d.x + f.x * d.y, d.z}
}

// What to aim at: part way up the ramp, which clears the front rim from any
// distance worth shooting from.
crusher_mark :: proc(team: Team_ID) -> vec3 {
	return crusher_to_world(team, {-CRUSHER_HALF - 0.45, 0, CRUSHER_RIM_Z + 1.1})
}

// Is this point in the hopper, heaped on top of it, or on the ramp down into
// it? A rock that is has been delivered: it is only waiting its turn.
crusher_in_hopper :: proc(team: Team_ID, p: vec3) -> bool {
	l := crusher_to_local(team, p)
	// A rock balanced on top of a side counts too, or it would sit there.
	wide := CRUSHER_HALF + (l.z > CRUSHER_RIM_Z + CRUSHER_CHEEK_H ? f32(0.3) : 0)
	if abs(l.y) > wide || l.x > CRUSHER_HALF || l.z < CRUSHER_ROLL_Z - 0.4 {
		return false
	}
	if l.x > -CRUSHER_HALF {
		return l.z < CRUSHER_RIM_Z + CRUSHER_CHEEK_H + 0.4
	}
	up := (-CRUSHER_HALF - l.x) / CRUSHER_RAMP_RUN
	return up < 1 && l.z > CRUSHER_RIM_Z && l.z < CRUSHER_RIM_Z + CRUSHER_CHEEK_H + 0.4 + up * CRUSHER_RAMP_RISE
}

// A minion bought here comes out of the chute in the front.
crusher_chute :: proc(team: Team_ID, slot: int) -> vec3 {
	side := f32(slot % 3 - 1) * 0.55
	p := crusher_to_world(team, {CRUSHER_HALF + 0.75, side, 0})
	p.z = WORLD_FLOOR_Z
	return p
}
