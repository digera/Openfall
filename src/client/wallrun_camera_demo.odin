package main

import "core:fmt"
import "core:math"

WALLRUN_CAMERA_CLEARANCE :: #config(WALLRUN_CAMERA_CLEARANCE,false)
#assert(!WALLRUN_CAMERA_CLEARANCE || (WALLRUN_AUTOPLAY && WALLRUN_GEOMETRY_DEMO==0 && !WALLRUN_TUNNEL_DEMO))

demo_camera_frame:int
demo_camera_active:bool
demo_camera_character:Character_State
demo_camera_desired:vec3
demo_camera_clipped,demo_camera_clear:[5]int
demo_camera_max_step,demo_camera_max_error:[5]f32
demo_camera_last_eye:vec3

// A render-only fixture: temporary geometry is copied into the actual scene,
// then restored before any further simulation or networking can observe it.
// Normal builds call the scene builder directly and never substitute a view.
render_scene_build :: proc(scene:^Render_Scene, sb:^Scene_Builder, gc:^Game_Client, aspect:f32) {
	when WALLRUN_CAMERA_CLEARANCE {
		if gc.phase==.Playing && gc.client_world.prediction.initialized && !gc.is_spectating && demo_camera_frame<240 {
			floors,solids:=world_floor_boxes,world_solid_boxes
			towers:=gc.client_world.towers; tower_ptr:=g_towers
			before:=gc.client_world.prediction.predicted_char; before_fx:=gc.fx
			defer {
				world_floor_boxes=floors; world_solid_boxes=solids
				gc.client_world.towers=towers; g_towers=tower_ptr; demo_camera_active=false
			}
			kind:=demo_camera_frame/48; frame:=demo_camera_frame%48
			anchor,endpoint,contact:=wallrun_demo_camera_geometry(gc,kind)
			demo_camera_character={pos=anchor-vec3{0,0,CHARACTER_HEIGHT_M*0.88},active=true}
			assert(!simulate_character_blocked(demo_camera_character.pos),"render fixture must start with a physically clear anchor")
			fraction:=1-f32(frame)/47
			demo_camera_desired=anchor+(endpoint-anchor)*fraction
			demo_camera_active=true
			render_scene_build_frame(scene,sb,gc,aspect)
			eye:=scene.view.eye
			expected:=fraction>contact ? anchor+(endpoint-anchor)*contact : demo_camera_desired
			error:=len_vec3(eye-expected); demo_camera_max_error[kind]=max(demo_camera_max_error[kind],error)
			assert(error<0.001 && world_point_free(eye,MOVEMENT_CAMERA.clearance),"actual scene camera must stop at clearance and follow correction decay back into free space")
			assert(vec3{scene.cam_data.x,scene.cam_data.y,scene.cam_data.z}==eye,"GPU camera and scene view must receive the same constrained eye")
			assert(gc.client_world.prediction.predicted_char==before && gc.fx==before_fx,"render-only clearance cannot alter movement momentum wall state or camera easing history")
			if len_vec3(eye-demo_camera_desired)>0.001 { demo_camera_clipped[kind]+=1 } else { demo_camera_clear[kind]+=1 }
			if frame>0 {
				step:=len_vec3(eye-demo_camera_last_eye); demo_camera_max_step[kind]=max(demo_camera_max_step[kind],step)
				assert(step<=len_vec3(endpoint-anchor)/47+0.001,"clearance release must not introduce an extra camera step")
			}
			demo_camera_last_eye=eye; demo_camera_frame+=1
			if frame==47 {
				assert(demo_camera_clipped[kind]>0 && demo_camera_clear[kind]>0,"each live camera path must both constrain and release")
				fmt.printf("[Camera clearance] kind=%d frames=48 constrained=%d clear=%d max_error=%.6f max_step=%.6f movement_unchanged=true\n",kind,demo_camera_clipped[kind],demo_camera_clear[kind],demo_camera_max_error[kind],demo_camera_max_step[kind])
			}
			return
		}
	}
	render_scene_build_frame(scene,sb,gc,aspect)
}

wallrun_demo_camera_geometry :: proc(gc:^Game_Client, kind:int) -> (anchor,endpoint:vec3, contact:f32) {
	for &b in world_floor_boxes { b={center={0,0,10},half={200,200,10}} }
	for &b in world_solid_boxes { b={center={190,190,5},half={1,1,5}} }
	gc.client_world.towers={}; g_towers=&gc.client_world.towers
	pad:=MOVEMENT_CAMERA.clearance
	switch kind {
	case 0: // Grazing the padded corner, with clear endpoints.
		world_solid_boxes[0]={center={0,0,5},half={1,1,5}}
		edge:=1+pad; sum:=2*edge-0.0002
		anchor={1.65,sum-1.65,3}; endpoint={sum-1.43,1.43,3}
		contact=(1.65-edge)/(anchor.x-endpoint.x)
	case 1,2: // Exposed core, then a surviving shell sphere.
		world:=&gc.client_world.towers; world.count=1
		t:=&world.towers[0]
		t^={max_count=3,live_count=kind==1 ? 1 : 3,node_radius=0.5,stack_step=2,core_height=5,design_height=5}
		for i in 0..<3 { t.nodes[i]={id=Node_ID(i+1),alive=kind==2 || i==2,hp=NODE_HP,max_hp=NODE_HP} }
		radius:=(kind==1 ? CORE_RADIUS : t.node_radius)+pad
		z:f32=kind==1 ? 2 : 4.5
		anchor={radius-0.0001,-0.963,z}; endpoint={radius-0.0001,0.73,z}
		contact=(0.963-math.sqrt(radius*radius-anchor.x*anchor.x))/(0.963+0.73)
	case 3: // Small gap in the allowed floor union.
		for &b in world_floor_boxes { b={center={190,190,10},half={1,1,10}} }
		edge:=pad-0.0005; center:=(2-edge)*0.5; half:=(2+edge)*0.5
		world_floor_boxes[0]={center={-center,0,10},half={half,2,10}}
		world_floor_boxes[1]={center={center,0,10},half={half,2,10}}
		anchor={-0.963,0,2}; endpoint={0.73,0,2}; contact=(0.963-0.0005)/(0.963+0.73)
	case 4: // Ordinary-size correction occluded by the actual solid wall.
		world_solid_boxes[0]={center={0,0,3},half={0.2,1,3}}
		anchor={-1,0,3}; endpoint={1,0,3}; contact=(1-0.2-pad)/2
	}
	return
}
