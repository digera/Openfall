package main

import "core:math"

test_wall_entry_buffer :: proc() {
	test_map()
	c:=runner(); i:=Input_State{move_fwd=1,yaw=-0.1,jump=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.vel.y>0 && c.vel.z>0 && c.hop.buffer_ticks==0,"jump pressed on first wall contact launches immediately")
	vz:=c.vel.z
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.z<vz && c.wallrun.lock_ticks>0,"held entry jump cannot repeat or bypass departed-face lock")
	c=runner(); c.pos.y=-0.98; c.vel={10,-6,0}; i={move_fwd=1,yaw=-0.54,jump=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.hop.buffer_ticks>0 && c.vel.z<=0,"early airborne jump waits briefly for contact")
	i.jump=false
	for _ in 0..<3 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.vel.y>0 && c.vel.z>0 && c.hop.buffer_ticks==0,"released early press is consumed on upcoming wall attachment")
	c=runner(); c.pos.y=-0.5; c.vel={10,-6,0}; i.jump=true
	for _ in 0..<8 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.wallrun.active && c.vel.z<=0 && c.hop.buffer_ticks==0,"expired entry buffer cannot jump just because Space remains held")
	c=runner(); c.wallrun={locked_normal={0,1,0},locked_plane=-1.2,lock_ticks=WALLRUN.lock_ticks}
	i={move_fwd=1,yaw=-0.1,jump=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.vel.z<=0,"buffered jump cannot create contact on a locked wall")
	world_solid_boxes[1]={center={0,2,10},half={100,0.5,10}}
	c=runner(); c.pos.y=1.2; c.vel={10,2,0}; c.wallrun={locked_normal={0,1,0},locked_plane=-1.2,lock_ticks=WALLRUN.lock_ticks}
	i={move_fwd=1,yaw=0.1,jump=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.y<0 && c.vel.z>0 && c.wallrun.locked_normal.y<0,"buffered entry jump can chain from the opposite wall immediately")
	c=runner(); c.pos.z=0; c.on_ground=true; i={move_fwd=1,yaw=-0.1,jump=true}
	for _ in 0..<5 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.wallrun.active && c.wallrun.lock_ticks==0 && c.vel.z<CHARACTER_JUMP_VELOCITY,"holding a ground jump enters a wall run without an automatic second jump")
	c=runner(); c.hop.buffer_ticks=2; i.jump=false
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.z>0 && c.hop.buffer_ticks==0,"last accepted buffered tick still launches at wall entry")
	c=runner(); c.hop.buffer_ticks=1
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.wallrun.active && c.vel.z<=0,"wall-entry buffer expires at the same boundary as ground buffering")
	test_map(); world_solid_boxes[0].center.y=-0.9
	world_solid_boxes[1]={center={0,0.9,10},half={100,0.5,10}}
	c=runner(); c.pos.y=0.1; c.vel={10,2,0}
	c.wallrun={normal={0,1,0},locked_normal={0,1,0},locked_plane=-0.1,lock_ticks=20,grace_ticks=4}
	i={move_fwd=1,yaw=0.1,jump=true}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.vel.y<0 && c.vel.z>0 && c.wallrun.locked_normal.y<0,"new opposite contact takes priority over old-wall grace in narrow corridors")
	// Translating a wall and player together must not change face lockout.
	angles:=[4]f32{0,0.7,1.57,-1}
	translations:=[3]vec3{{0,0,0},{100,100,0},{-100,50,0}}
	for angle in angles {
		old_normal:=vec3{math.cos(angle),math.sin(angle),0}
		new_normal:=vec3{math.cos(angle+0.08),math.sin(angle+0.08),0}
		for translation in translations {
			base:=vec3{-3,4,6}+translation
			c=runner(); c.pos=base+old_normal*0.1
			c.vel=vec3{-new_normal.y,new_normal.x,0}*10-new_normal*0.1
			c.wallrun={locked_normal=old_normal,locked_plane=dot_vec3(base,old_normal),lock_ticks=20}
			i={move_fwd=1,yaw=angle+0.08+math.PI/2}
			expect(!wallrun_enter(&c,i,new_normal),"nearby shallow face cannot bypass re-grab lock when translated across the map")
			c.pos+=old_normal
			expect(wallrun_enter(&c,i,new_normal),"separate parallel face remains eligible after translating the same setup")
		}
	}
	test_map(); c=runner(); i={move_fwd=1,yaw=-0.1}
	attached_ticks:=0
	for _ in 0..<int(WALLRUN.max_ticks)+1 {
		simulate_character_step(&c,i,SIMULATION_DT)
		if c.wallrun.active { attached_ticks+=1 }
	}
	expect(attached_ticks==int(WALLRUN.max_ticks),"wall-run duration counts the first attached tick and matches configured limit")
	expect(!c.wallrun.active && c.wallrun.grace_ticks>0 && c.wallrun.lock_ticks>0,"natural timeout leaves with grace and face lock")
	test_map(); world_solid_boxes[0].center.y=-20
	c=runner(); c.pos={0,0,0}; c.vel={12,0,0}; c.on_ground=true; i={move_fwd=1,crouch=true}
	slide_ticks:=0
	for _ in 0..<int(SLIDE.max_ticks)+1 {
		simulate_character_step(&c,i,SIMULATION_DT)
		if c.slide.active { slide_ticks+=1 }
	}
	expect(slide_ticks==int(SLIDE.max_ticks) && c.slide.crouched,"slide duration also counts exactly the configured number of active ticks")

	test_map(); c=runner(); i={move_fwd=-1,yaw=0}
	before:=wallrun_speed(c.vel)
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && wallrun_speed(c.vel)<before && c.vel.x>0,"reverse input brakes at first wall contact instead of granting an entry boost")
	expect(c.wallrun.lock_ticks==0 && !simulate_character_blocked(c.pos),"declined reverse entry creates no artificial face lock or penetration")
	i.move_fwd=1
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.wallrun.active,"forward input can start a run immediately after a declined reverse entry")

	// At steep approach angles, inward velocity can hide a wish against the
	// surviving tangent. Use the same post-contact direction as an active run.
	c=runner(); c.vel={4,-10,0}; i={move_fwd=1,yaw=math.atan2(f32(-1),f32(-0.6))}
	expect(!wallrun_enter(&c,i,{0,1,0}),"steep inward approach cannot hide reverse input along the wall")
	components:=[2]f32{WALLRUN.reverse_dot-0.01,WALLRUN.reverse_dot+0.01}
	for component,index in components {
		c=runner(); i={move_fwd=1,yaw=math.atan2(-math.sqrt(1-component*component),component)}
		entered:=wallrun_enter(&c,i,{0,1,0})
		expect(entered==(index==1),"entry and sustain use the same reverse-input threshold along the tangent")
	}
	test_map(); world_solid_boxes[0].center.y=-20
	air_components:=[2]f32{WALLRUN.reverse_dot+0.05,WALLRUN.reverse_dot-0.05}
	for component,index in air_components {
		c=runner(); c.pos={0,0,6}; c.vel={12,0,0}
		i={move_fwd=1,yaw=math.atan2(math.sqrt(1-component*component),component)}
		simulate_character_step(&c,i,SIMULATION_DT)
		if index==0 {
			expect(abs(wallrun_speed(c.vel)-12)<0.001,"air steering preserves pace on the non-braking side of configured reverse threshold")
		} else {
			expect(wallrun_speed(c.vel)<11.99,"air steering brakes on the reversing side of configured threshold")
		}
	}
}
