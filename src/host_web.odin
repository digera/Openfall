#+build js
package main

// The browser half of host_native.odin. A page has no environment, no sockets
// and nothing to quit to, so web/openfall.js supplies them: settings from the
// page's address, and a datagram endpoint. The client's endpoint is a WebSocket
// to the live server or a server running in a worker of the same page; the
// worker's own endpoint is that page.
//
// A browser cannot send UDP, but nothing above this file knows: packets keep
// their sizes and their loss tolerance, whatever carries them.

foreign import host_js "openfall_host"

@(default_calling_convention = "contextless", private = "file")
foreign host_js {
	env_get :: proc(name: string, buf: []u8) -> int ---
	net_open :: proc(port: i32) -> bool ---
	net_close :: proc() ---
	net_send :: proc(data: []u8, to: i32) -> bool ---
	net_recv :: proc(buf: []u8, from: ^i32) -> int ---
}

host_env :: proc(buf: []u8, name: string) -> string {
	n := env_get(name, buf)
	return string(buf[:clamp(n, 0, len(buf))])
}

host_exit :: proc(code: int) -> ! {
	panic("the game asked to quit")
}

// Which page a datagram came from. The client has one peer, the server.
Net_Address :: struct {
	peer: i32,
}

Network_Endpoint :: struct {
	bound: bool,
	port:  u16,
}

network_init :: proc(endpoint: ^Network_Endpoint, port: u16) -> bool {
	endpoint.bound = net_open(i32(port))
	endpoint.port = port
	return endpoint.bound
}

network_shutdown :: proc(endpoint: ^Network_Endpoint) {
	if endpoint.bound {
		net_close()
		endpoint.bound = false
	}
}

network_send :: proc(endpoint: ^Network_Endpoint, buffer: []u8, size: int, to: Net_Address) -> bool {
	if !endpoint.bound || size <= 0 {
		return false
	}
	return net_send(buffer[:size], to.peer)
}

network_receive :: proc(endpoint: ^Network_Endpoint, buffer: []u8) -> (bytes_read: int, from: Net_Address, ok: bool) {
	if !endpoint.bound {
		return 0, {}, false
	}
	n := net_recv(buffer, &from.peer)
	return n, from, n > 0
}

// The page decides which server it talks to (web/openfall.js).
network_resolve :: proc(host: string, port: u16) -> (address: Net_Address, ok: bool) {
	return {}, true
}
