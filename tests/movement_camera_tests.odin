package main

import "core:fmt"

test_movement_camera :: proc() {
	dip,velocity:=camera_landing_step(0,-MOVEMENT_CAMERA.landing_max_kick,0.25)
	energy:=MOVEMENT_CAMERA.landing_stiffness*dip*dip+velocity*velocity
	expect(energy<=MOVEMENT_CAMERA.landing_max_kick*MOVEMENT_CAMERA.landing_max_kick,"landing camera cannot gain energy during a quarter-second hitch")
	expect(abs(dip)<0.03,"landing hitch keeps the camera dip small")
	frame_rates:=[4]int{10,30,60,144}
	expected_dip,expected_velocity:=camera_landing_step(0,-MOVEMENT_CAMERA.landing_max_kick,1)
	for fps in frame_rates {
		x:f32=0; v:=-MOVEMENT_CAMERA.landing_max_kick
		previous_energy:=v*v
		stable:=true
		for _ in 0..<fps {
			x,v=camera_landing_step(x,v,1/f32(fps))
			current_energy:=MOVEMENT_CAMERA.landing_stiffness*x*x+v*v
			stable=stable && current_energy<=previous_energy+0.000001
			previous_energy=current_energy
		}
		expect(stable,"landing spring loses energy at every tested frame rate")
		expect(abs(x-expected_dip)<0.000001 && abs(v-expected_velocity)<0.000001,"landing spring response is independent of frame partition")
	}
	x:f32=0; v:=-MOVEMENT_CAMERA.landing_max_kick
	frame_times:=[4]f32{0.02,0.25,0.5,0.23}
	for dt in frame_times { x,v=camera_landing_step(x,v,dt) }
	expect(abs(x-expected_dip)<0.000001 && abs(v-expected_velocity)<0.000001,"mixed long frames preserve the landing spring trajectory")
	x,v=camera_landing_step(-0.01,0.02,0)
	expect(x== -0.01 && v==0.02,"zero camera delta leaves the spring unchanged")
	x,v=camera_landing_step(-0.01,0.02,-0.1)
	expect(x== -0.01 && v==0.02,"negative camera delta cannot run the spring backward")
	x,v=camera_landing_step(0,0,5)
	expect(x==0 && v==0,"resting landing camera stays at rest after a long frame")
	x,v=camera_landing_step(0,-MOVEMENT_CAMERA.landing_max_kick,5)
	expect(abs(x)<0.000001 && abs(v)<0.000001,"landing camera settles after a multi-second stall")
	test_combined_camera_bank()
	test_camera_corner_clearance()
	test_camera_ore_clearance()
	test_camera_floor_clearance()
}

test_combined_camera_bank :: proc() {
	// The renderer adds strafe and wall roll. A fast incoming strafe can lean
	// toward the wall before attachment; both components must ease consistently.
	initial:=-CHARACTER_MAX_SPEED*MOVEMENT_CAMERA.strafe_roll_per_speed
	w:=Wallrun_State{active=true,normal={0,1,0}}
	velocity:=vec3{20,-20,0}
	reference_strafe:=camera_strafe_roll_step(initial,velocity,true,0,0.125)
	reference_wall:=wallrun_roll_step(0,w,0,0.125)
	partitions:=[6]int{1,2,4,8,16,30}
	max_error:f32
	for count in partitions {
		strafe,wall:=initial,f32(0)
		for _ in 0..<count {
			strafe=camera_strafe_roll_step(strafe,velocity,true,0,0.125/f32(count))
			wall=wallrun_roll_step(wall,w,0,0.125/f32(count))
		}
		max_error=max(max_error,abs(strafe+wall-reference_strafe-reference_wall))
	}
	fmt.printf("[Combined camera bank] entry_partition_error=%.6f radians\n",max_error)
	expect(max_error<0.000002,"combined rendered bank follows the same wall-entry trajectory through a 125 ms hitch or split frames")
	states:=[2]bool{false,true}
	for active in states {
		before:f32=0.04
		expect(camera_strafe_roll_step(before,velocity,active,0,0)==before && camera_strafe_roll_step(before,velocity,active,0,-0.1)==before,"non-positive camera time cannot reverse or reset strafe easing")
	}
	// Approach, first wall, departure, opposite wall, instant buffered jump,
	// then settling. Compare at every transition, before decay can hide errors.
	walls:=[6]Wallrun_State{{},w,{},Wallrun_State{active=true,normal={0,-1,0}},{},{}}
	velocities:=[6]vec3{velocity,{30,0,0},{24,17,0},{-18,0,0},{-20,-15,0},{}}
	yaws:=[6]f32{0,0,0.2,3.0,2.8,2.8}
	durations:=[6]f32{0.08,0.125,0.05,0.05,0.02,1}
	reference_strafes,reference_walls:[6]f32
	reference_strafe=initial; reference_wall=0
	for duration,index in durations {
		reference_strafe=camera_strafe_roll_step(reference_strafe,velocities[index],walls[index].active,yaws[index],duration)
		reference_wall=wallrun_roll_step(reference_wall,walls[index],yaws[index],duration)
		reference_strafes[index]=reference_strafe; reference_walls[index]=reference_wall
	}
	for count in partitions {
		strafe,wall:=initial,f32(0); bounded,aim_stable:=true,true; error:f32
		for duration,index in durations {
			for _ in 0..<count {
				old_strafe,old_wall:=strafe,wall
				strafe_target:=walls[index].active ? 0 : -dot_vec3(velocities[index],camera_right(yaws[index]))*MOVEMENT_CAMERA.strafe_roll_per_speed
				wall_target:=wallrun_roll_target(walls[index],yaws[index])
				strafe=camera_strafe_roll_step(strafe,velocities[index],walls[index].active,yaws[index],duration/f32(count))
				wall=wallrun_roll_step(wall,walls[index],yaws[index],duration/f32(count))
				bounded=bounded && strafe>=min(old_strafe,strafe_target)-1e-6 && strafe<=max(old_strafe,strafe_target)+1e-6 && wall>=min(old_wall,wall_target)-1e-6 && wall<=max(old_wall,wall_target)+1e-6
				_,_,forward:=camera_view_basis(yaws[index],0.6,strafe+wall)
				aim_stable=aim_stable && len_vec3(forward-camera_forward(yaws[index],0.6))<1e-6
			}
			error=max(error,abs(strafe-reference_strafes[index])+abs(wall-reference_walls[index]))
		}
		expect(error<0.000002,"combined camera easing is frame-partition independent across entry departure opposite-wall chaining and instant jumps")
		expect(bounded && aim_stable,"combined bank changes smoothly without component overshoot or aim-direction changes")
		expect(abs(strafe+wall)<0.0001,"combined camera bank settles to neutral after movement stops")
	}
}
