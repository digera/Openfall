#+build js
package main

// The server inside a browser page: the same match with the same bots, in a
// Web Worker, for playing when there is no live server to reach. It cannot
// block, so instead of server_run's loop the worker (web/server_worker.js)
// calls server_step on a timer.

import "core:fmt"

@(private = "file")
web_server: ^Server

main :: proc() {
	web_server = new(Server)
	if !server_init(web_server, server_port_from_env()) {
		fmt.eprintln("Failed to initialize server")
		web_server = nil
		return
	}
	server_run_start(web_server)
}

// A timer that fires late owes more than one tick; server_run_due resyncs the
// clock past four, so this catches up to there and no further.
@(export)
server_step :: proc() {
	if web_server == nil {
		return
	}
	for _ in 0 ..< 4 {
		server_run_due(web_server)
	}
	free_all(context.temp_allocator)
}
