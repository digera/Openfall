package main

import "core:math"

WALLRUN_COURSE :: #config(WALLRUN_COURSE, false)
WALLRUN_DEBUG :: #config(WALLRUN_DEBUG, WALLRUN_COURSE)
WALLRUN_TUNNEL_DEMO :: #config(WALLRUN_TUNNEL_DEMO, false)
WALLRUN_SLIDE_CYCLE_COURSE :: #config(WALLRUN_SLIDE_CYCLE_COURSE,false)
#assert(!WALLRUN_TUNNEL_DEMO || WALLRUN_COURSE)
WALLRUN_GEOMETRY_DEMO :: #config(WALLRUN_GEOMETRY_DEMO, 0) // 1 angled, 2 short, 3 corner, 4 bend, 5 segments, 6 ore
#assert(WALLRUN_GEOMETRY_DEMO>=0 && WALLRUN_GEOMETRY_DEMO<=6)
#assert(WALLRUN_GEOMETRY_DEMO==0 || (WALLRUN_COURSE && !WALLRUN_TUNNEL_DEMO))
#assert(!WALLRUN_SLIDE_CYCLE_COURSE || (WALLRUN_COURSE && WALLRUN_GEOMETRY_DEMO==0 && !WALLRUN_TUNNEL_DEMO))
WALLRUN_ORE_SPAWN :: vec3{-61.066,-74.3,3.401} // platform top plus padded foot-sample clearance
WALLRUN_ORE_BREAK_DEMO :: #config(WALLRUN_ORE_BREAK_DEMO,false)
#assert(!WALLRUN_ORE_BREAK_DEMO || WALLRUN_GEOMETRY_DEMO==6)
WALLRUN_ORE_FAST_DEMO :: #config(WALLRUN_ORE_FAST_DEMO,false)
#assert(!WALLRUN_ORE_FAST_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO))
WALLRUN_ORE_SEAM_DEMO :: #config(WALLRUN_ORE_SEAM_DEMO,false)
#assert(!WALLRUN_ORE_SEAM_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO))
WALLRUN_ORE_REVERSE_DEMO :: #config(WALLRUN_ORE_REVERSE_DEMO,false)
#assert(!WALLRUN_ORE_REVERSE_DEMO || WALLRUN_ORE_SEAM_DEMO)
WALLRUN_ORE_CHAIN_DEMO :: #config(WALLRUN_ORE_CHAIN_DEMO,false)
#assert(!WALLRUN_ORE_CHAIN_DEMO || (WALLRUN_GEOMETRY_DEMO==6 && !WALLRUN_ORE_BREAK_DEMO && !WALLRUN_ORE_SEAM_DEMO && !WALLRUN_ORE_FAST_DEMO))
WALLRUN_ORE_CHAIN_BASES :: [3]vec3{{-62,-72,0},{-58.785416,-71.5875,0},{-59.97842,-68.55804,0}}
#assert(len(WALLRUN_ORE_CHAIN_BASES)<=MAX_PYLONS)
WALLRUN_ORE_REVERSE_SPAWN :: vec3{-61.066,-69.5,3.401}

// Opt-in course uses the existing box renderer and collision representation.
// South apron: parallel corridor; east: 30-degree wall and short segments;
// north: a right-angle inside corner. Ordinary arena data is untouched.
wallrun_course_init :: proc() {
	when WALLRUN_SLIDE_CYCLE_COURSE { wallrun_slide_cycle_course_init(); return }
	for &b in world_floor_boxes { b = {center={0,0,7}, half={120,120,7}} }
	for &b in world_solid_boxes { b = {center={110,110,3}, half={1,1,3}} }
	world_solid_boxes[0] = {center={12,-74,4}, half={18,0.5,4}}
	world_solid_boxes[1] = {center={12,-68,4}, half={18,0.5,4}}
	world_solid_boxes[2] = {center={43,-67,4}, half={12,0.5,4}, yaw=math.PI/6}
	world_solid_boxes[3] = {center={43,-56,4}, half={3,0.5,4}}
	world_solid_boxes[4] = {center={53,-56,4}, half={3,0.5,4}}
	world_solid_boxes[5] = {center={63,-56,4}, half={3,0.5,4}}
	world_solid_boxes[6] = {center={72,-48,4}, half={0.5,8,4}}
	world_solid_boxes[7] = {center={64,-40,4}, half={8,0.5,4}}
	world_solid_boxes[8] = {center={42,-82,1.6}, half={5,2,0.3}} // low slide tunnel
	world_solid_boxes[9] = {center={-45,-52.5,4},half={10,0.5,4}}
	world_solid_boxes[10] = {half={10,0.5,4},yaw=-0.14}
	world_solid_boxes[10].center=vec3{-35,-52,4}+box_unrot(&world_solid_boxes[10],{10,-0.5,0})
	world_solid_boxes[11]={center={-46,-64.5,4},half={2,0.5,4}}
	world_solid_boxes[12]={center={-40,-64.5,4},half={2,0.5,4}}
	world_solid_boxes[13]={center={-61.066,-74,1.65},half={0.55,0.75,1.65}} // ore approach platform
	when WALLRUN_ORE_REVERSE_DEMO { wallrun_ore_reverse_course_init() }
	else when WALLRUN_ORE_SEAM_DEMO { wallrun_ore_seam_init() }
}

wallrun_slide_cycle_course_init :: proc() {
	// Long open apron: enough travel for four wall/landing/slide loops, with
	// no opposite wall interrupting the intentional return to the ground.
	for &b in world_floor_boxes { b={center={0,0,7},half={600,600,7}} }
	for &b in world_solid_boxes { b={center={590,590,4},half={1,1,4}} }
	world_solid_boxes[0]={center={0,-74,4},half={500,0.5,4}}
}

wallrun_ore_seam_init :: proc() {
	world_solid_boxes[14]={center={-61.75,-62,2.5},half={0.3,10,2.5}}
}

wallrun_ore_reverse_course_init :: proc() {
	wallrun_ore_seam_init()
	world_solid_boxes[13].center={WALLRUN_ORE_REVERSE_SPAWN.x,WALLRUN_ORE_REVERSE_SPAWN.y,1.65}
}

// Opt-in ore section: a surviving crown exposes the real cylindrical core.
// Use the normal tower representation so collision, rendering and snapshots
// exercise the same path as arena ore. Both endpoints rebuild it on reset.
wallrun_ore_course_init :: proc(world: ^Tower_World) {
	t:=&world.towers[0]
	t^={pylon_id=0,base={-62,-72,0},owner=.None,ore=.Gold,tough=1,
		max_count=3,node_radius=0.5,stack_step=2,design_height=5,design_radius=0.8}
	tower_build_full(t)
	for index in 0..<2 { t.nodes[index].alive=false; t.nodes[index].hp=0 }
	tower_resort_nodes(t); tower_recompute(t)
	world.dirty[0]=true
	when WALLRUN_ORE_CHAIN_DEMO { wallrun_ore_chain_init(world) }
}

// Tall exposed cores leave room above a sustained airborne chain. Each next
// core lies across the ordinary sprint-speed launch path from its predecessor.
wallrun_ore_chain_init :: proc(world: ^Tower_World) {
	world.count=max(world.count,len(WALLRUN_ORE_CHAIN_BASES))
	for base,index in WALLRUN_ORE_CHAIN_BASES {
		t:=&world.towers[index]
		t^={pylon_id=Pylon_ID(index),base=base,owner=.None,ore=.Gold,tough=1,
			max_count=8,node_radius=0.5,stack_step=2,design_height=15,design_radius=0.8}
		tower_build_full(t)
		for node_index in 0..<7 { t.nodes[node_index].alive=false; t.nodes[node_index].hp=0 }
		tower_resort_nodes(t); tower_recompute(t)
		world.dirty[index]=true
	}
}
