package main

import "core:math"
import "core:fmt"

test_wall_identity :: proc() {
	// A real airborne traversal leaves the end of one short wall and reaches
	// the next coplanar segment before the departed-wall timer has expired.
	test_map()
	world_solid_boxes[0]={center={-3,0,5},half={2,0.5,5}}
	world_solid_boxes[1]={center={3,0,5},half={2,0.5,5}}
	c:=runner(); c.pos={-1.8,0.8,4}; c.vel={15,-0.2,0}
	entries:=0; previous:=false; second_while_locked:=false
	for _ in 0..<25 {
		i:=Input_State{move_fwd=1,yaw=0}
		simulate_character_step(&c,i,SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos),"coplanar wall traversal must remain clear")
		if c.wallrun.active && !previous {
			entries+=1
			if entries==2 { second_while_locked=c.wallrun.lock_ticks>0 && c.pos.x>0 }
		}
		previous=c.wallrun.active
	}
	expect(entries==2 && second_while_locked,"separate coplanar short wall can attach before departed-wall lock expires")

	// Connected shallow faces are still the departed wall even when their
	// bend has carried the new contact away from the old face's plane.
	test_map()
	bend:f32= -0.25
	world_solid_boxes[0]={center={-10,-0.5,5},half={10,0.5,5}}
	world_solid_boxes[1]={half={10,0.5,5},yaw=bend}
	world_solid_boxes[1].center=box_unrot(&world_solid_boxes[1],{10,-0.5,5})
	c=runner(); c.pos={-1,0.23,5}; c.vel={12,-0.2,0}
	simulate_character_step(&c,{move_fwd=1,yaw=-0.1},SIMULATION_DT)
	assert(c.wallrun.active,"connected-face fixture must first attach")
	wallrun_leave(&c,true)
	tangent:=vec3{math.cos(bend),math.sin(bend),0}
	normal:=vec3{-tangent.y,tangent.x,0}
	c.pos=tangent*4+normal*(CHARACTER_RADIUS_M+abs(normal.x)*CHARACTER_RADIUS_M*0.7+0.01)+vec3{0,0,5}
	c.vel=tangent*12-normal*0.2
	simulate_character_step(&c,{move_fwd=1,yaw=bend-0.1},SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.lock_ticks>0,"connected bent face keeps departed-wall lock beyond old-plane tolerance")
	expect(c.wallrun.locked_surfaces==3,"connected bend records both solid pieces in the departed-wall mask")
	expect(!wallrun_locked(&c,-normal,2),"opposite face stays eligible even on the same connected solid component")
	c.wallrun.lock_ticks=0
	expect(!wallrun_locked(&c,normal,2),"connected-face lock ends exactly when its timer expires")

	test_map(); world_solid_boxes[0]={center={3,0,5},half={2,0.5,5}}
	c=runner(); c.pos={0.55,0.71,4}; c.vel={8,-0.2,0}
	oblique_entry:=false; sustained:=0; entry_speed:f32=0
	for _ in 0..<20 {
		simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
		assert(!simulate_character_blocked(c.pos),"rounded segment entry must remain outside the solid")
		if c.wallrun.active {
			if sustained==0 { oblique_entry=abs(c.wallrun.normal.x)>0.5; entry_speed=wallrun_speed(c.vel) }
			sustained+=1
			assert(abs(wallrun_speed(c.vel)-entry_speed)<0.005,"rounded segment entry must keep its boosted speed")
		}
	}
	expect(oblique_entry && sustained>=18 && c.wallrun.active && abs(c.wallrun.normal.x)<0.01,"rounded end-cap entry continues onto the same solid's flat face")
	c.wallrun={locked_normal={-0.7071068,0.7071068,0},locked_surfaces=1,lock_ticks=WALLRUN.lock_ticks}
	expect(wallrun_locked(&c,{0,1,0},1),"departed rounded cap cannot immediately regrab its own flat face")
	expect(!wallrun_locked(&c,{0,1,0},2) && !wallrun_locked(&c,{0,-1,0},1),"corner lock still permits disconnected and opposite faces")
	w:=Wallrun_State{active=true,normal={0,1,0},surface=1}
	expect(!wallrun_contact_matches(w,{1,0,0},1),"same-solid identity does not permit an abrupt right-angle wall turn")
	c=runner(); c.pos={4.9,0.73,4}; c.vel={8,-0.01,0}
	simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
	assert(c.wallrun.active,"outgoing corner fixture must first attach")
	for _ in 0..<8 {
		simulate_character_step(&c,{move_fwd=1,yaw=0},SIMULATION_DT)
		if !c.wallrun.active { break }
	}
	expect(!c.wallrun.active && c.wallrun.grace_ticks>0 && c.vel.x>8 && abs(c.vel.y)<0.05,"straight input leaves a trailing rounded cap without being steered behind the wall")

	test_map()
	for index in 0..<3 { world_solid_boxes[index]={center={f32(index)*2,0,5},half={1,0.5,5}} }
	world_solid_boxes[3]={center={6.02,0,5},half={1,0.5,5}}
	expect(wallrun_surface_component(1)==7 && wallrun_surface_component(3)==7,"touching wall component follows transitive joins in both directions")
	expect(wallrun_surface_component(4)==8,"a real gap prevents connected-wall lock propagation")
	world_solid_boxes[3]={center={0,0,15.02},half={1,0.5,5}}
	expect(wallrun_surface_component(4)==8,"vertically separated solids do not share a wall identity")
	angles:=[3]f32{0.37,0.7853982,-1.1}
	for angle in angles {
		test_map()
		t:=vec3{math.cos(angle),math.sin(angle),0}; n:=vec3{-t.y,t.x,0}
		world_solid_boxes[0]={center={0,0,5},half={3,0.2,5},yaw=angle}
		world_solid_boxes[1]={center=n*0.5+vec3{0,0,5},half={3,0.2,5},yaw=angle}
		expect(wallrun_surface_component(1)==1,"overlapping axis bounds do not join separate rotated walls")
		world_solid_boxes[1].center=t*6+vec3{0,0,5}
		expect(wallrun_surface_component(1)==3,"rotated wall endpoints share identity when they actually touch")
	}

	p:=movement_test_snapshot(c,100)
	p.local_wallrun.surface=u8(WALLRUN_SURFACE_COUNT); p.local_wallrun.locked_surfaces=WALLRUN_SURFACE_BITS
	buf:[MAX_PACKET_SIZE]u8
	size:=serialize_server_snapshot(&p,buf[:]); decoded,ok:=deserialize_server_snapshot(buf[:size])
	expect(ok && decoded.local_wallrun==p.local_wallrun,"all valid contact and lock-mask bits survive owner snapshot serialization")
	buf[0]=PROTOCOL_VERSION-1
	_,ok=deserialize_server_snapshot(buf[:size])
	expect(!ok,"previous protocol is rejected instead of misreading extended wall state")
	p.local_wallrun.surface=255
	size=serialize_server_snapshot(&p,buf[:]); _,ok=deserialize_server_snapshot(buf[:size])
	expect(!ok,"out-of-range wall contact identity is rejected")
	when WALLRUN_SURFACE_COUNT<32 {
		p.local_wallrun.surface=0; p.local_wallrun.locked_surfaces=~WALLRUN_SURFACE_BITS
		size=serialize_server_snapshot(&p,buf[:]); _,ok=deserialize_server_snapshot(buf[:size])
		expect(!ok,"lock-mask bits outside the map's solid table are rejected")
	}
	fmt.printf("[Movement wire] protocol=%d wall_bytes=%d worst_snapshot=%d budget=%d\n",PROTOCOL_VERSION,WALLRUN_WIRE_BYTES,SNAPSHOT_WORST_BYTES,MAX_PACKET_SIZE)
	test_wall_cap_matrix()
	test_wall_face_guards()
}

test_wall_cap_matrix :: proc() {
	bases:=[4]f32{0,0.37,math.PI/2,-1.1}
	speeds:=[5]f32{4,6,12,25,30}
	signs:=[2]f32{-1,1}
	gaps:=[3]f32{0.01,0.08,0.13}
	approaches:=[2]f32{0,0.2}
	cases,failed,radial_entries:int
	for base in bases { for speed in speeds { for direction in signs { for face in signs { for gap in gaps { for approach in approaches {
		// The minimum-speed and maximum-reach boundary cases are parallel
		// grazes. At the other settings also cover an inward approach; retain
		// the original 96 cases that exposed early cap detachment.
		if approach>0 && (speed==4 || gap>0.08) { continue }
		test_map(); world_solid_boxes[0]={center={0,0,10},half={4,0.5,10},yaw=base}
		forward:=vec3{math.cos(base),math.sin(base),0}*direction
		normal:=vec3{-math.sin(base),math.cos(base),0}*face
		clearance:=0.5+CHARACTER_RADIUS_M+abs(normal.x)*CHARACTER_RADIUS_M*0.7+gap
		c:=runner(); c.pos=forward*(-4.5)+normal*clearance+vec3{0,0,6}; c.vel=forward*speed-normal*approach
		input:=Input_State{move_fwd=1,yaw=math.atan2(forward.y,forward.x)}
		entries,core_ticks:int
		clear,continuous,kept_speed,core_attached:=true,true,true,true
		exited:=false; exit_forward:f32=0
		pace:f32=0
		for tick in 0..<int(math.ceil(720/speed)) {
			before:=c.pos; was_active:=c.wallrun.active
			raw_normal,_,raw_contact:=wallrun_probe(c.pos,-normal,WALLRUN.probe)
			simulate_character_step(&c,input,SIMULATION_DT)
			if c.wallrun.active && !was_active {
				entries+=1; pace=wallrun_speed(c.vel)
				if raw_contact && abs(dot_vec3(raw_normal,forward))>0.1 { radial_entries+=1 }
			}
			clear=clear && !simulate_character_blocked(c.pos)
			continuous=continuous && len_vec3(c.pos-before)<len_vec3(c.vel)*SIMULATION_DT+0.002
			if entries>0 {
				kept_speed=kept_speed && wallrun_speed(c.vel)>=pace-0.01
				if c.wallrun.active { kept_speed=kept_speed && abs(wallrun_speed(c.vel)-pace)<0.01 }
			}
			x:=dot_vec3(c.pos,forward)
			if x> -2 && x<2 { core_ticks+=1; core_attached=core_attached && c.wallrun.active }
			if was_active && !c.wallrun.active {
				exited=c.wallrun.grace_ticks>0 && x>3.8 && !c.on_ground
				exit_forward=dot_vec3(c.vel,forward)/wallrun_speed(c.vel)
				break
			}
		}
		passed:=entries==1 && core_ticks>0 && core_attached && clear && continuous && kept_speed && exited && exit_forward>0.995
		if !passed {
			failed+=1
			fmt.printf("[Cap failure] base=%.3f speed=%.1f direction=%.0f face=%.0f gap=%.2f inward=%.2f entries=%d core=%d attached=%v clear=%v continuous=%v speed_ok=%v exit=%v forward=%.4f pos=%v normal=%v\n",base,speed,direction,face,gap,approach,entries,core_ticks,core_attached,clear,continuous,kept_speed,exited,exit_forward,c.pos,c.wallrun.normal)
		}
		cases+=1
	} } } } } }
	fmt.printf("[Cap matrix] cases=%d failures=%d radial_entries=%d\n",cases,failed,radial_entries)
	expect(failed==0,"rotated short-wall entries sustain speed and contact until a forward trailing-edge departure")
	expect(radial_entries>0,"short-wall matrix exercises rounded incoming contacts")
}

test_wall_face_guards :: proc() {
	test_map(); world_solid_boxes[0]={center={0,0,5},half={4,0.5,5}}
	n:=norm_vec3(vec3{-1,1,0}); wish:=vec3{1,0,0}
	pos:=vec3{-4.1,0.75,4}
	expect(wallrun_face_normal(pos,n,wish,1)==vec3{0,1,0},"grazing padded corner can select the adjacent clear physical wall face")
	expect(wallrun_face_normal({-4.1,0.6,4},n,wish,1)==n,"a face behind the hull clearance plane cannot replace a rounded contact")
	expect(wallrun_face_normal({-4.1,1,4},n,wish,1)==n,"physical face selection cannot extend the contact reach")
	expect(wallrun_face_normal(pos,n,{0,-1,0},1)==n,"physical face selection does not turn head-on input into a side run")
	expect(wallrun_face_normal(pos,n,wish,0)==n && wallrun_face_normal(pos,n,wish,255)==n,"unknown geometry retains its collision normal")
	expect(wallrun_face_normal(pos,{0,0,1},wish,1)==vec3{0,0,1},"floor contact cannot become a vertical wall face")
	slope:=norm_vec3(vec3{-1,1,1})
	expect(wallrun_face_normal(pos,slope,wish,1)==slope,"steep contact cannot become a vertical wall face")
}
