package main

import "core:fmt"
import "core:math"

checks: int
expect :: proc(ok: bool, name: string) {
	assert(ok, name)
	checks += 1
	fmt.println("PASS", name)
}

test_map :: proc() {
	g_towers = nil
	for &b in world_floor_boxes { b = {center={0,0,10}, half={200,200,10}} }
	for &b in world_solid_boxes { b = {center={190,190,5}, half={1,1,5}} }
	world_solid_boxes[0] = {center={0,-2,10}, half={100,0.5,10}}
}

runner :: proc() -> Character_State {
	return {pos={0,-1.2,6}, vel={10,-2,0}, health=HEALTH_MAX, stamina=STAMINA_MAX, active=true}
}

main :: proc() {
	test_map()
	i := Input_State{move_fwd=1, yaw=-0.1}
	c := runner()
	before := wallrun_speed(c.vel)
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(c.wallrun.active, "airborne angled approach starts run")
	expect(wallrun_speed(c.vel) >= before, "entry preserves and boosts horizontal speed")
	expect(c.wallrun.normal.y > 0.99, "contact normal points away from wall")
	expect(!simulate_character_blocked(c.pos), "entry stays outside geometry")
	first_gravity := wallrun_gravity(c.wallrun)
	for _ in 0..<45 { simulate_character_step(&c, i, SIMULATION_DT) }
	expect(c.wallrun.active && c.vel.z < 0 && c.vel.z > -WALLRUN.max_fall, "run drifts downward slowly")
	expect(wallrun_gravity(c.wallrun) > first_gravity, "gravity curves upward with time")
	expect(wallrun_speed(c.vel) >= before, "sustained run keeps momentum")
	i.jump = true
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(!c.wallrun.active && c.vel.y > 0 && c.vel.x > 0 && c.vel.z > 0, "jump pushes out forward and upward")
	expect(wallrun_speed(c.vel) >= before, "wall jump preserves horizontal speed")
	expect(c.wallrun.lock_ticks > 0 && c.wallrun.grace_ticks == 0, "jump consumes grace and locks departed wall")
	c.pos = {0,-1.2,6}; c.vel = {10,-2,0}; i.jump = false
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(!c.wallrun.active, "same wall cannot immediately be grabbed again")
	world_solid_boxes[1] = {center={0,2,10}, half={100,0.5,10}}
	c.pos = {0,1.2,6}; c.vel = {10,2,0}; i.yaw = 0.1
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.normal.y < -0.99, "opposite wall chains despite old lock")
	c = runner(); i.yaw=-0.1
	simulate_character_step(&c, i, SIMULATION_DT)
	world_solid_boxes[0].center.y = -20
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.grace_ticks > 0, "short wall exit grants grace")
	i.jump=true
	simulate_character_step(&c, i, SIMULATION_DT)
	expect(c.vel.y > 0 && c.vel.z > 0, "jump in grace uses departed wall")
	test_map(); c=runner(); i.jump=false
	simulate_character_step(&c, i, SIMULATION_DT)
	world_solid_boxes[0].center.y=-20
	for _ in 0..<int(WALLRUN.grace_ticks)+2 { simulate_character_step(&c,i,SIMULATION_DT) }
	i.jump=true; vz:=c.vel.z
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.z < vz, "expired grace cannot wall jump")
	test_map(); c=runner(); c.on_ground=true; c.pos.z=0; i.jump=false
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active, "grounded movement never attaches")
	c=runner(); c.vel={0,-10,0}; i.yaw=-math.PI/2
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active, "head-on impact is not a wall run")
	c=runner(); c.vel={1,-0.1,0}; i.yaw=-0.1
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active, "too slow to attach")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT)
	c.wallrun.ticks=WALLRUN.max_ticks
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.lock_ticks > 0, "timeout exits with regrab lock")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT)
	i.move_str=-1; i.move_fwd=0; i.yaw=0
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active, "deliberate input away detaches")
	c=runner(); i={move_fwd=1,yaw=-0.1}; simulate_character_step(&c,i,SIMULATION_DT)
	c.dead=true; simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.wallrun == Wallrun_State{}, "death clears wall state")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT); character_touchdown(&c)
	expect(c.wallrun == Wallrun_State{}, "landing clears wall state")
	w:=Wallrun_State{active=true,normal={0,1,0},locked_normal={-1,0,0},locked_plane=32.5,ticks=45,lock_ticks=18,grace_ticks=4}
	p:=Server_Snapshot_Packet{local_wallrun=w}
	buf:[MAX_PACKET_SIZE]u8
	size:=serialize_server_snapshot(&p,buf[:])
	decoded,ok:=deserialize_server_snapshot(buf[:size])
	expect(ok && decoded.local_wallrun == w, "snapshot preserves wall state exactly")
	expect(size == SNAPSHOT_HEADER_BYTES, "snapshot byte accounting stays exact")
	for n in 0..<size { _,valid:=deserialize_server_snapshot(buf[:n]); expect(!valid,"truncated snapshot rejected") }
	expect(wallrun_roll_target(w,0) < 0, "camera banks away from left wall")
	fmt.printf("WALLRUN: %d checks passed\n",checks)
}
