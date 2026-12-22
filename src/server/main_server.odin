#+build !js
package main

import "core:fmt"

// Headless server main entry point

main :: proc() {
	main_server()
}

main_server :: proc() {
	server := new(Server)
	if !server_init(server, server_port_from_env()) {
		fmt.eprintln("Failed to initialize server")
		return
	}
	server_run(server)
}
