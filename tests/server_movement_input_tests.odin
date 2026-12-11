package main

import "core:fmt"
import "core:math"

input_test_server: Server
input_test_history: [181]Character_State
input_test_inputs: [181]Input_State

main :: proc() {
	server:=&input_test_server
	world_map_init(); wallrun_course_init()
	server.towers.count=1; wallrun_ore_course_init(&server.towers)
	g_towers=&server.towers
	id:=entity_spawn(&server.world,WALLRUN_ORE_SPAWN,.Alpha,math.PI/2)
	assert(id!=INVALID_ENTITY)
	server.world.characters[id].hop.ground_ticks=HOP_GROUND_TICKS_MAX
	server.client_count=1; client:=&server.clients[0]; client.entity_id=id
	input_test_history[0]=server.world.characters[id]
	ref:=input_test_history[0]
	wall_ticks:int; jumped:bool
	for tick in 1..=180 {
		input:=input_quantize(Input_State{move_fwd=1,sprint=true,yaw=ref.wallrun.active ? math.atan2(ref.vel.y,ref.vel.x) : math.PI/2+0.1,jump=ref.wallrun.active && ref.wallrun.ticks>=24})
		if ref.wallrun.active { wall_ticks+=1 }
		before:=ref.wallrun.active
		simulate_character_step(&ref,input,SIMULATION_DT)
		jumped=jumped || (before && !ref.wallrun.active && ref.vel.z>0)
		input_test_inputs[tick]=input; input_test_history[tick]=ref
	}
	assert(wall_ticks==24 && jumped,"input fixture must traverse the fast curved wall and jump")
	last_ack:u32
	dropped,recovered,server_wall_ticks:int
	for tick in 1..=182 {
		// Two consecutive missing datagrams are recovered by the ordinary
		// three-input redundancy before the primed queue can underflow.
		lost:=tick==20 || tick==21 || tick==34 || tick==35 || tick==44 || tick==45
		if tick<=180 {
			if lost { dropped+=1 } else {
				for offset in 0..<INPUT_REDUNDANCY {
					sequence:=tick-offset
					if sequence>0 { client_queue_input(client,u32(sequence),input_test_inputs[sequence]) }
				}
			}
		}
		server_apply_client_inputs(server)
		if tick<INPUT_BUFFER_TARGET {
			assert(!client.has_applied && client.input_count==tick,"startup must prime the jitter buffer before consuming input")
		} else {
			assert(client.has_applied && client.last_applied_tick==last_ack+1,"recoverable packet gaps must not repeat or skip a movement input")
			last_ack=client.last_applied_tick
			if last_ack==20 || last_ack==21 || last_ack==34 || last_ack==35 || last_ack==44 || last_ack==45 { recovered+=1 }
		}
		simulate_world_step(&server.world)
		c:=server.world.characters[id]
		expected:=input_test_history[last_ack]
		assert(len_vec3(c.pos-expected.pos)<0.00001 && len_vec3(c.vel-expected.vel)<0.00001 && c.wallrun==expected.wallrun && c.hop==expected.hop,"server input buffering must preserve authoritative movement and timers exactly")
		if c.wallrun.active { server_wall_ticks+=1 }
	}
	assert(last_ack==180 && dropped==6 && recovered==6 && server_wall_ticks==24)
	fmt.printf("[Server movement input] ticks=%d missing=%d recovered=%d wall_ticks=%d exact=true\n",last_ack,dropped,recovered,server_wall_ticks)
}
