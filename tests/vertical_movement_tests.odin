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
	c=runner(); c.pos={0,0,3.12}; c.vel={9,0,-30}
	simulate_character_step(&c,{jump=true},SIMULATION_DT)
	expect(!c.on_ground && c.pos.z>3 && c.vel.z==CHARACTER_JUMP_VELOCITY && c.vel.x==9,"buffered jump fires on swept touchdown and retains momentum")
	c=runner(); c.pos={0,0,3.12}; c.vel={0,0,-30}
	simulate_character_step(&c,{},SIMULATION_DT); rest:=c.pos
	for _ in 0..<60 { simulate_character_step(&c,{},SIMULATION_DT) }
	expect(c.on_ground && c.pos==rest,"swept touchdown remains stable on a thin ledge")
}
