package main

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
}
