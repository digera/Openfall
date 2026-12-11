package main

import "core:fmt"

// Test-only deterministic mining event after movement, before the snapshot.
// The ordinary mining function removes the last node and marks it dirty;
// clients learn about it through the normal authoritative packet path.
wallrun_demo_break_ore :: proc(server: ^Server) {
	when WALLRUN_ORE_BREAK_DEMO {
		t:=&server.towers.towers[0]
		if t.live_count==0 || server.tick_id%2!=0 { return }
		for id in 1..<MAX_ENTITIES {
			c:=&server.world.characters[id]
			if !c.active || c.dead || !c.wallrun.active || c.wallrun.surface!=u8(NUM_SOLID_BOXES+1) || c.wallrun.ticks<3 { continue }
			_,mined:=tower_mine(&server.towers,0,tower_node_world_pos(t,2),t.node_radius,NODE_HP,Entity_ID(id),.Alpha)
			assert(mined && t.live_count==0,"ore destruction fixture must mine the remaining crown")
			fmt.printf("[Ore break] tick=%d attached_ticks=%d mined=true\n",server.tick_id,c.wallrun.ticks)
			return
		}
	}
}
