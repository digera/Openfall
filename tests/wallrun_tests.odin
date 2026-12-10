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
	when AIR_JUMP_TESTS {
		test_air_jumps()
		fmt.printf("AIR JUMP: %d checks passed\n",checks)
		return
	}
	when WALLRUN_ORE_FAST_DEMO {
		when WALLRUN_ORE_REVERSE_DEMO { test_ore_seam_course(true) }
		else when WALLRUN_ORE_SEAM_DEMO { test_ore_seam_course() }
		else { test_ore_fast_course() }
		return
	}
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
	w:=Wallrun_State{active=true,normal={0,1,0},locked_normal={-1,0,0},locked_plane=32.5,ticks=45,lock_ticks=18,grace_ticks=4,surface=u8(WALLRUN_SURFACE_COUNT),locked_surfaces=(u32(1)<<uint(WALLRUN_SURFACE_COUNT-1))|0x4003}
	p:=Server_Snapshot_Packet{local_wallrun=w}
	buf:[MAX_PACKET_SIZE]u8
	size:=serialize_server_snapshot(&p,buf[:])
	decoded,ok:=deserialize_server_snapshot(buf[:size])
	expect(ok && decoded.local_wallrun == w, "snapshot preserves wall state exactly")
	expect(size == SNAPSHOT_HEADER_BYTES, "snapshot byte accounting stays exact")
	for n in 0..<size { _,valid:=deserialize_server_snapshot(buf[:n]); expect(!valid,"truncated snapshot rejected") }
	expect(wallrun_roll_target({},0)==0, "inactive wall run targets neutral camera bank")
	test_map()
	c=runner(); c.pos.y=-0.99; c.vel={20,-20,0}; i={move_fwd=1,yaw=-math.PI/4}
	before=wallrun_speed(c.vel)
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.wallrun.active, "fast approach attaches at swept contact")
	expect(wallrun_speed(c.vel)>=before && !simulate_character_blocked(c.pos), "fast entry preserves speed without penetration")
	// Rotated walls at both handednesses and several incoming speeds.
	angles := [5]f32{-0.7,-0.3,0.0,0.3,0.7}
	speeds := [3]f32{5,15,29}
	for angle in angles {
		for speed in speeds {
			test_map()
			b:=&world_solid_boxes[0]; b.center={0,0,10}; b.yaw=angle
			n:=box_unrot(b,{0,1,0}); tangent:=box_unrot(b,{1,0,0})
			c=runner(); c.pos=n*(0.5+CHARACTER_RADIUS_M+abs(n.x)*CHARACTER_RADIUS_M*0.7+0.06); c.pos.z=6
			c.vel=(tangent-n*0.1)*speed; i={move_fwd=1,yaw=angle-0.1}
			before=wallrun_speed(c.vel)
			start:=c.pos
			for _ in 0..<30 { simulate_character_step(&c,i,SIMULATION_DT) }
			expect(c.wallrun.active && !simulate_character_blocked(c.pos), "rotated-wall run remains attached and outside geometry")
			expect(wallrun_speed(c.vel)>=before-0.001, "rotated-wall run preserves speed")
			expect(dot_vec3(c.pos-start,tangent)>speed*0.5*0.95,"rotated-wall position advances without collision jitter")
		}
	}
	// A physical chain: no position/velocity edits between the two wall entries.
	test_map(); world_solid_boxes[1]={center={0,2,10},half={100,0.5,10}}
	c=runner(); i={move_fwd=1,yaw=-0.1}
	simulate_character_step(&c,i,SIMULATION_DT)
	i.jump=true; simulate_character_step(&c,i,SIMULATION_DT)
	i.jump=false; i.yaw=0.5
	chained:=false; grounded:=false
	for _ in 0..<90 {
		simulate_character_step(&c,i,SIMULATION_DT)
		grounded=grounded || c.on_ground
		if c.wallrun.active && c.wallrun.normal.y < -0.99 { chained=true; break }
	}
	expect(chained && !grounded, "wall jump physically chains to opposite wall without landing")
	// A corner must stop an impossible head-on path safely, not teleport through it.
	test_map(); world_solid_boxes[1]={center={4,0,10},half={0.5,10,10}}
	c=runner(); i={move_fwd=1,yaw=-0.1}
	for _ in 0..<60 { simulate_character_step(&c,i,SIMULATION_DT); assert(!simulate_character_blocked(c.pos),"corner penetration") }
	expect(c.pos.x < 3.5 && !c.wallrun.active,"inside corner terminates obstructed run without clipping")
	// Exact coyote and cooldown boundaries, not approximate seconds.
	test_map(); i={move_fwd=1,yaw=-0.1}; c=runner()
	simulate_character_step(&c,i,SIMULATION_DT); wallrun_leave(&c,true)
	c.pos.y=0
	for _ in 0..<int(WALLRUN.grace_ticks)-1 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.wallrun.grace_ticks==1,"grace remains through final eligible tick")
	i.jump=true; simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.z>0 && c.wallrun.grace_ticks==0,"last grace tick still jumps exactly once")
	vz=c.vel.z; simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.vel.z<vz,"holding jump cannot repeat a grace jump")
	c=runner(); i.jump=false; simulate_character_step(&c,i,SIMULATION_DT); wallrun_leave(&c,false)
	c.wallrun.lock_ticks=2; c.vel={10,-1,0}
	wallrun_tick(&c,i,false,SIMULATION_DT)
	expect(!c.wallrun.active && c.wallrun.lock_ticks==1,"lock rejects the final locked tick")
	wallrun_tick(&c,i,false,SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.lock_ticks==0,"same wall becomes eligible at lock expiry")
	// Presentation easing is independent of rendering frequency and cannot overshoot.
	view_yaws:=[4]f32{0,math.PI/2,math.PI,-math.PI/2}
	view_pitches:=[3]f32{-0.9,0,0.9}
	for yaw in view_yaws {
		for pitch in view_pitches {
			for side in -1..=1 {
				if side==0 { continue }
				normal:=camera_right(yaw)*f32(side)
				bank:=wallrun_roll_target(Wallrun_State{active=true,normal=normal},yaw)
				right,up,forward:=camera_view_basis(yaw,pitch,bank)
				expect(dot_vec3(up,normal)>0.01,"rendered camera banks away from either wall at any heading")
				assert(abs(dot_vec3(right,up))<1e-6 && abs(dot_vec3(up,forward))<1e-6 && abs(len_vec3(up)-1)<1e-6,"camera basis must remain orthonormal")
				assert(len_vec3(forward-camera_forward(yaw,pitch))<1e-6,"bank must not rotate aim direction")
			}
		}
	}
	rates:=[3]int{30,60,144}
	for rate in rates {
		roll:f32=0
		for _ in 0..<rate { roll=wallrun_roll_step(roll,w,0,1/f32(rate)) }
		expect(abs(roll-wallrun_roll_target(w,0))<0.00001,"camera tilt converges across render rates")
		last:=roll
		roll=wallrun_roll_step(roll,{},0,1/f32(rate))
		expect(abs(roll)<abs(last) && roll*last>0,"camera eases back without snapping or overshooting")
		for _ in 0..<rate { roll=wallrun_roll_step(roll,{},0,1/f32(rate)) }
		expect(abs(roll)<0.00001,"camera returns to neutral")
	}
	p.entity_count=MAX_SNAPSHOT_ENTITIES; p.minion_count=MAX_SNAPSHOT_MINIONS
	p.projectile_count=MAX_SNAPSHOT_PROJECTILES; p.strike_count=MAX_SNAPSHOT_STRIKES
	p.beam_count=MAX_SNAPSHOT_BEAMS; p.combat_event_count=MAX_SNAPSHOT_COMBAT_EVENTS
	p.tower_count=MAX_SNAPSHOT_TOWERS; p.chunk_count=MAX_SNAPSHOT_CHUNKS; p.pad_count=MAX_SNAPSHOT_PADS
	size=serialize_server_snapshot(&p,buf[:])
	decoded,ok=deserialize_server_snapshot(buf[:size])
	expect(size==SNAPSHOT_WORST_BYTES && size<=MAX_PACKET_SIZE && ok,"full-capacity snapshot fits and decodes")
	expect(decoded.local_wallrun==w,"full packet preserves exact wall-run state")
	// Replay real quantized inputs after a serialized wall state and delayed ack.
	test_map(); world_solid_boxes[1]={center={0,2,10},half={100,0.5,10}}
	authority:=runner(); pred:=Client_Prediction{}
	client_prediction_reconcile(&pred,0,authority)
	ack_state:Character_State
	for tick in 1..=100 {
		inp:=input_quantize(Input_State{move_fwd=1,yaw=tick>20 ? 0.5 : -0.1,jump=tick==20})
		simulate_character_step(&authority,inp,SIMULATION_DT)
		client_prediction_step(&pred,u32(tick),inp)
		if tick==18 { ack_state=authority }
	}
	p={local_wallrun=ack_state.wallrun,local_hop=ack_state.hop}
	size=serialize_server_snapshot(&p,buf[:]); decoded,ok=deserialize_server_snapshot(buf[:size])
	ack_state.wallrun=decoded.local_wallrun; ack_state.hop=decoded.local_hop
	client_prediction_reconcile(&pred,18,ack_state)
	expect(pred.predicted_char.pos==authority.pos && pred.predicted_char.vel==authority.vel && pred.predicted_char.wallrun==authority.wallrun,"delayed authoritative replay matches chained movement exactly")
	expect(pred.mispredict_count==0 && pred.smooth_offset==vec3{},"deterministic wall replay adds no camera correction")
	test_map(); i={move_fwd=1,yaw=-0.1}; c=runner(); c.vel.z=CHARACTER_JUMP_VELOCITY
	start_z:=c.pos.z
	for _ in 0..<60 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(c.wallrun.active && c.vel.z<0 && c.pos.z<start_z+2,"upward entry arcs into a downward drift instead of floating")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT)
	character_apply_blast(&c,{0,1,0.5},8)
	expect(!c.wallrun.active && c.wallrun.grace_ticks==0 && c.vel.y>0 && c.vel.z>0,"blast interrupts wall run without swallowing impulse")
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active,"blast cannot immediately reattach to departed wall")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT); wallrun_leave(&c,true)
	gust_launch(&c)
	expect(c.wallrun.grace_ticks==0 && c.vel.z>0,"gust consumes stale wall grace and preserves launch")
	c=runner(); simulate_character_step(&c,i,SIMULATION_DT); entity_respawn(&c,.Alpha,1)
	expect(c.wallrun==Wallrun_State{} && c.hop==Hop_State{},"respawn removes attachment timers and jump latch")
	// Walkable union boundaries are walls too; internal seams are not.
	test_map(); for &b in world_floor_boxes { b={center={0,0,10},half={100,2,10}} }
	world_solid_boxes[0].center={150,150,10}
	c=runner(); c.pos.y=-1.7
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(c.wallrun.active && c.wallrun.normal.y>0.99,"arena boundary wall supports running")
	// One very short segment: finish at free space, retain XY speed and grace.
	test_map(); world_solid_boxes[0].half.x=0.4
	c=runner(); before=wallrun_speed(c.vel)
	for _ in 0..<6 { simulate_character_step(&c,i,SIMULATION_DT) }
	expect(!c.wallrun.active && c.wallrun.grace_ticks>0 && wallrun_speed(c.vel)>=before,"short segment exit preserves speed and grants grace")
	// No floor/ceiling grab, no negative gravity, no speed-cap growth exploit.
	expect(!wallrun_enter(&c,i,{0,0,1}),"floor normals cannot start wall runs")
	expect(!wallrun_enter(&c,i,{0,0,-1}),"ceiling normals cannot start wall runs")
	test_map(); c=runner(); c.vel={30,0,0}; i={move_fwd=1,yaw=0}
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(abs(wallrun_speed(c.vel)-CHARACTER_MAX_SPEED)<0.001,"entry respects existing horizontal speed ceiling")
	i.jump=true; simulate_character_step(&c,i,SIMULATION_DT)
	expect(abs(wallrun_speed(c.vel)-CHARACTER_MAX_SPEED)<0.001,"wall jump at speed ceiling retains capped momentum")
	test_map(); c=runner(); i={move_fwd=1,yaw=-0.1}; simulate_character_step(&c,i,SIMULATION_DT)
	i.move_fwd=-1
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && c.vel.x>0,"reverse input detaches and brakes without instant reversal")
	c=runner(); i={move_fwd=1,yaw=-0.1}; simulate_character_step(&c,i,SIMULATION_DT)
	before=wallrun_speed(c.vel); i.move_fwd=0
	simulate_character_step(&c,i,SIMULATION_DT)
	expect(!c.wallrun.active && abs(wallrun_speed(c.vel)-before)<0.001,"releasing movement detaches without killing speed")
	test_sliding()
	test_movement_wire_replay()
	test_vertical_movement()
	test_wall_entry_buffer()
	test_remote_movement()
	test_movement_camera()
	test_wall_contact_corrections()
	test_wall_slide_cycles()
	test_movement_stress()
	test_wall_bends()
	test_wall_identity()
	test_ore_wallrun()
	fmt.printf("MOVEMENT: %d checks passed\n",checks)
}
