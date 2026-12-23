package main

test_vertical_movement :: proc() {
	test_map(); world_solid_boxes[0]={center={0,0,3.005},half={10,10,0.005}}
	c:=runner(); c.pos={0,0,3.12}; c.vel={10,0,-30}
	simulate_character_step(&c,{},SIMULATION_DT)
	expect(c.on_ground && c.pos.z>3 && !simulate_character_blocked(c.pos),"fast descent lands above a thin ledge instead of passing through sample gaps")
	expect(c.landing.fall_speed>30 && abs(wallrun_speed(c.vel)-10)<0.001,"swept landing records impact and keeps horizontal momentum")
	fall_speeds:=[3]f32{18,25,30}
	start_offsets:=[3]f32{0,0.2,0.4}
	stances:=[2]bool{false,true}
	for crouched in stances {
		for speed in fall_speeds {
			for offset in start_offsets {
				test_map(); world_solid_boxes[0]={center={0,0,3.005},half={10,10,0.005}}
				if crouched { world_solid_boxes[1]={center={0,0,5},half={10,10,0.5}} }
				c=runner(); c.pos={0,0,(crouched ? 3.18 : 3.12)+offset}; c.vel={9,0,-speed}; c.slide.crouched=crouched
				assert(!simulate_character_blocked(c.pos,character_height(c)),"vertical fixture must start clear")
				for _ in 0..<4 {
					simulate_character_step(&c,{crouch=crouched},SIMULATION_DT)
					assert(!simulate_character_blocked(c.pos,character_height(c)),"vertical sweep must not penetrate")
					if c.on_ground { break }
				}
				expect(c.on_ground && c.pos.z>3 && c.vel.x==9,"thin-ledge landing is safe across fall speeds, heights and stances")
			}
		}
	}
	test_map(); world_solid_boxes[0]={center={0,0,3.005},half={10,10,0.005}}
	c=runner(); c.pos={0,0,1.3}; c.vel={9,0,CHARACTER_MAX_RISE}
	simulate_character_step(&c,{},SIMULATION_DT)
	expect(!c.on_ground && c.vel.z==0 && c.pos.z>1.43 && c.pos.z<1.44 && c.vel.x==9,"upward sweep closes the ceiling gap without snapping or losing XY speed")
	eye:=camera_safe_eye(c,c.pos+vec3{0,0,CHARACTER_EYE_HEIGHT_M})
	expect(world_point_free(eye,0.05),"standing camera stays clear at tight ceiling contact")
	origin:=character_eye_position(c)
	expect(world_point_free(origin,MOVEMENT_CAMERA.clearance) && origin==eye,"gameplay eye matches clear camera origin at ceiling contact")
	entities:=entity_world_init()
	shooter:=entity_spawn(&entities,c.pos,.Alpha)
	target:=entity_spawn(&entities,c.pos+vec3{4,0,0},.Beta)
	entities.characters[shooter].yaw=0
	entities.spell_states[shooter].channel_spell=.Thunderbolt
	beams_tick(&entities,0,SIMULATION_DT,true)
	expect(entities.spell_states[shooter].beam.hit==target,"authoritative beam can fire below a tight ceiling instead of starting inside it")
	c=runner(); c.pos={0,0,3.12}; c.vel={9,0,-30}
	simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(!c.on_ground && c.pos.z>3 && c.vel.z==CHARACTER_JUMP_VELOCITY && c.vel.x==9,"buffered jump fires on swept touchdown and retains momentum")
	c=runner(); c.pos={0,0,3.12}; c.vel={0,0,-30}
	simulate_character_step(&c,{},SIMULATION_DT); rest:=c.pos
	for _ in 0..<60 { simulate_character_step(&c,{},SIMULATION_DT) }
	expect(c.on_ground && c.pos==rest,"swept touchdown remains stable on a thin ledge")
	test_map(); world_solid_boxes[0]={center={0,0,2},half={0.01,10,2}}
	c=runner(); c.pos={-1,0,0}; c.on_ground=true
	eye=camera_safe_eye(c,{1,0,CHARACTER_EYE_HEIGHT_M})
	expect(eye.x<0 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"camera sweep cannot cross a thin wall even when its desired endpoint is clear")
	test_map(); world_solid_boxes[0]={center={0,0,2},half={1,1,2}}
	c.pos={1.4,0.5,0}
	eye=camera_safe_eye(c,{0.5,1.4,CHARACTER_EYE_HEIGHT_M})
	expect(eye.x>1 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"camera interpolation cannot cut through an outside corner")
	desired:=c.pos+vec3{0,0,CHARACTER_EYE_HEIGHT_M}
	expect(camera_safe_eye(c,desired)==desired,"unobstructed camera keeps exact intended position")
	test_map(); world_solid_boxes[0]={center={5,0,1.6},half={2,2,0.3}}
	c.pos={5,0,0}; c.slide.crouched=true
	eye=camera_safe_eye(c,c.pos+vec3{0,0,CHARACTER_EYE_HEIGHT_M})
	expect(world_point_free(eye,MOVEMENT_CAMERA.clearance) && eye.z>SLIDE.eye_height,"crouch camera easing is constrained at the low roof")
	origin=character_eye_position(c)
	expect(origin==c.pos+vec3{0,0,SLIDE.eye_height},"crouched gameplay eye keeps its configured height when clear")
	entities=entity_world_init(); shooter=entity_spawn(&entities,c.pos,.Alpha); target=entity_spawn(&entities,{9,0,0},.Beta)
	entities.characters[shooter].slide.crouched=true
	entities.characters[shooter].yaw=0; entities.spell_states[shooter].channel_spell=.Thunderbolt
	beams_tick(&entities,0,SIMULATION_DT,true)
	expect(entities.spell_states[shooter].beam.hit==target,"authoritative crouched beam fires out from below tunnel cover")
}
