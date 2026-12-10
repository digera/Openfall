package main

import "core:math"
import "core:fmt"

test_ore_seam_gap :: proc() {
	test_map()
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	movement_ore_world.towers[0].base={}; g_towers=&movement_ore_world
	world_solid_boxes[0]={center={0.25,6,2.5},half={0.3,5,2.5}}
	c:=runner(); c.pos={0.934,1.03,3.19}; c.vel={-0.2,-30,0}
	input:=input_quantize(Input_State{move_fwd=1,yaw= -math.PI/2})
	assert(wallrun_try_contact(&c,input,SIMULATION_DT) && c.wallrun.surface==1,"gap fixture must start on the flat wall")
	_,surface,found:=wallrun_probe(c.pos+c.vel*SIMULATION_DT,-c.wallrun.normal,WALLRUN.probe+wallrun_speed(c.vel)*SIMULATION_DT)
	assert(found && surface==u8(NUM_SOLID_BOXES+1),"gap fixture must see ore through the scheduling look-ahead")
	before:=c
	simulate_character_step(&c,input,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.surface==1 && c.wallrun.lock_ticks>0 && c.wallrun.grace_ticks>0,"seeing distant ore in a sweep look-ahead cannot bridge a real contact gap")
	expect(!simulate_character_blocked(c.pos) && wallrun_speed(c.vel)>=wallrun_speed(before.vel)-0.005 && wallrun_speed(c.pos-(before.pos+before.vel*SIMULATION_DT))<0.002,"gap departure keeps free travel and momentum without attraction to ore")
}

test_ore_static_seams :: proc(reverse: bool = false) {
	test_map()
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	movement_ore_world.towers[0].base={}
	g_towers=&movement_ore_world
	speeds:=[6]f32{4,8,12,18,24,30}
	starts:=[5]f32{-0.03,-0.08,-0.14,-0.22,-0.32}
	directions:=[2]f32{1,-1}
	cases,failures:int
	for speed in speeds { for start in starts { for direction in directions { for angle_index in 0..<16 {
		angle:=f32(angle_index)*math.PI/8
		n:=vec3{math.cos(angle),math.sin(angle),0}
		t:=vec3{-n.y,n.x,0}*direction
		// The flat face is tangent to the core at the seam and extends away.
		world_solid_boxes[0]={center=n*0.25+t*5+vec3{0,0,2.5},half={0.3,5,2.5},yaw=angle}
		radial:=n*(CORE_RADIUS+CHARACTER_RADIUS_M+0.01)+t*(reverse ? -start : start)
		support_x:=reverse ? n.x : radial.x
		x_offset:f32=abs(support_x)>0.001 ? (support_x>0 ? 1 : -1)*CHARACTER_RADIUS_M*0.7 : 0
		c:=runner(); c.pos=radial+vec3{x_offset,0,3.19}; c.vel=t*(reverse ? -speed : speed)-n*0.2
		input:=input_quantize(Input_State{move_fwd=1,yaw=math.atan2(c.vel.y,c.vel.x)})
		probe:=c
		if simulate_character_blocked(c.pos) || !wallrun_try_contact(&probe,input,SIMULATION_DT) || probe.wallrun.surface!=(reverse ? 1 : u8(NUM_SOLID_BOXES+1)) { continue }
		pace:=wallrun_speed(probe.vel)
		crossed,failed:bool
		ore_ticks:int
		for tick in 0..<12 {
			before:=c.pos
			simulate_character_step(&c,input,SIMULATION_DT)
			crossed=crossed || c.wallrun.surface==(reverse ? u8(NUM_SOLID_BOXES+1) : 1)
			if reverse && c.wallrun.surface==u8(NUM_SOLID_BOXES+1) { ore_ticks+=1 }
			if !c.wallrun.active || c.wallrun.ticks!=u8(tick+1) || c.wallrun.lock_ticks!=0 || c.wallrun.grace_ticks!=0 || abs(wallrun_speed(c.vel)-pace)>0.005 || simulate_character_blocked(c.pos) || wallrun_speed(c.pos-before)>pace*SIMULATION_DT+0.002 {
				if failures<12 { fmt.printf("[Ore seam failure] speed=%.0f start=%.2f direction=%.0f angle=%d tick=%d active=%v wall_tick=%d surface=%d lock=%d\n",speed,start,direction,angle_index,tick,c.wallrun.active,c.wallrun.ticks,c.wallrun.surface,c.wallrun.lock_ticks) }
				failed=true; break
			}
			input.yaw=math.atan2(c.vel.y,c.vel.x); input=input_quantize(input)
			// Stop after proving curved continuation, before a full fast lap
			// reaches the unrelated back face of the attached box.
			if reverse && ore_ticks>=3 { break }
		}
		cases+=1
		if failed || !crossed || (reverse && ore_ticks<3) { failures+=1 }
	} } } }
	fmt.printf("[Ore static seams] reverse=%v cases=%d failures=%d\n",reverse,cases,failures)
	expect(cases==960 && failures==0,"wall seams preserve one run, momentum and clear hulls in both directions across substep timing")
}

test_ore_seam_course :: proc(reverse: bool = false) {
	test_map(); wallrun_course_init(); wallrun_ore_seam_init()
	if reverse { wallrun_ore_reverse_course_init() }
	movement_ore_world={count=1}; wallrun_ore_course_init(&movement_ore_world)
	g_towers=&movement_ore_world
	c:=runner(); c.pos=reverse ? WALLRUN_ORE_REVERSE_SPAWN : WALLRUN_ORE_SPAWN; c.vel={}; c.on_ground=true
	attached_ticks,entries,curve_ticks:int
	previous,crossed,launched:bool
	last_normal:vec3
	pace:f32
	for tick in 1..=180 {
		input:=input_quantize(Input_State{move_fwd=launched ? 0 : 1,sprint=true,yaw=c.wallrun.active ? math.atan2(c.vel.y,c.vel.x) : (reverse ? -math.PI/2-0.1 : math.PI/2+0.1),jump=c.wallrun.active && (reverse ? curve_ticks>=3 : c.wallrun.ticks>=24) && crossed})
		simulate_character_step(&c,input,SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos),"seam course hull must stay clear")
		if c.wallrun.active {
			attached_ticks+=1; last_normal=c.wallrun.normal
			if !previous {
				entries+=1; pace=wallrun_speed(c.vel)
				assert(c.wallrun.surface==(reverse ? 15 : u8(NUM_SOLID_BOXES+1)),"seam course must start on its expected face")
			}
			crossed=crossed || c.wallrun.surface==(reverse ? u8(NUM_SOLID_BOXES+1) : 15)
			if reverse && c.wallrun.surface==u8(NUM_SOLID_BOXES+1) { curve_ticks+=1 }
			assert(c.wallrun.ticks==u8(attached_ticks) && c.wallrun.lock_ticks==0 && abs(wallrun_speed(c.vel)-pace)<0.01,"seam course must preserve one run and its speed")
		}
		if previous && !c.wallrun.active { launched=c.vel.z>0 && dot_vec3(c.vel,last_normal)>1 }
		previous=c.wallrun.active
	}
	fmt.printf("[Ore seam course] reverse=%v entries=%d wall_ticks=%d curve_ticks=%d crossed=%v outward_jump=%v\n",reverse,entries,attached_ticks,curve_ticks,crossed,launched)
	expect(entries==1 && (reverse ? curve_ticks==3 : attached_ticks==24) && crossed && launched,"playable ore seam course crosses and jumps outward without a reset in either direction")
}
