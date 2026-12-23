#+build !js
package main

// What the game asks of the machine it runs on: its environment, a way to
// quit, and a datagram endpoint. This is the desktop and dedicated-server
// half; host_web.odin is the browser's. core:os does not build for the
// browser, so shared code comes through here instead of importing it.

import "core:fmt"
import "core:net"
import "core:os"

host_env :: proc(buf: []u8, name: string) -> string {
	return os.get_env_buf(buf, name)
}

host_exit :: proc(code: int) -> ! {
	os.exit(code)
}

// ---------------------------------------------------------------------------
// Endpoint: a UDP socket

Net_Address :: net.Endpoint

Network_Endpoint :: struct {
	socket: net.UDP_Socket,
	bound:  bool,
	port:   u16,
}

network_init :: proc(endpoint: ^Network_Endpoint, port: u16) -> bool {
	socket, err := net.make_bound_udp_socket(net.IP4_Any, int(port))
	if err != nil {
		fmt.eprintln("Failed to bind UDP socket:", err)
		return false
	}
	endpoint.socket = socket
	endpoint.bound = true
	endpoint.port = port
	net.set_blocking(socket, false)
	if port != 0 {
		fmt.printf("Network endpoint bound to UDP port %d\n", port)
	}
	return true
}

network_shutdown :: proc(endpoint: ^Network_Endpoint) {
	if endpoint.bound {
		net.close(endpoint.socket)
		endpoint.bound = false
	}
}

network_send :: proc(endpoint: ^Network_Endpoint, buffer: []u8, size: int, to: Net_Address) -> bool {
	if !endpoint.bound || size <= 0 {
		return false
	}
	_, err := net.send_udp(endpoint.socket, buffer[:size], to)
	return err == nil
}

network_receive :: proc(endpoint: ^Network_Endpoint, buffer: []u8) -> (bytes_read: int, from: Net_Address, got: Receive_Result) {
	if !endpoint.bound {
		return 0, {}, .Drained
	}
	n, ep, err := net.recv_udp(endpoint.socket, buffer)
	if err == .Would_Block {
		return 0, {}, .Drained
	}
	// An empty datagram, one too big for the buffer, or Windows reporting that
	// something we sent earlier found no one home. None of them says anything
	// about the packets queued behind it.
	if err != nil || n <= 0 {
		return 0, {}, .Skip
	}
	return n, ep, .Data
}

// The address and port as bytes, for the join token's hash. `buf` holds 18.
net_address_bytes :: proc(address: Net_Address, buf: []u8) -> int {
	n := 0
	switch a in address.address {
	case net.IP4_Address:
		b := a
		n = copy(buf, b[:])
	case net.IP6_Address:
		b := transmute([16]u8)a
		n = copy(buf, b[:])
	}
	buf[n], buf[n + 1] = u8(address.port >> 8), u8(address.port)
	return n + 2
}

net_address_same_host :: proc(a, b: Net_Address) -> bool {
	return a.address == b.address
}

net_address_loopback :: proc(address: Net_Address) -> bool {
	// The socket is IPv4 only.
	a, v4 := address.address.(net.IP4_Address)
	return v4 && a[0] == 127
}

network_resolve :: proc(host: string, port: u16) -> (address: Net_Address, ok: bool) {
	if host == "localhost" || host == "127.0.0.1" {
		return {address = net.IP4_Loopback, port = int(port)}, true
	}
	resolved, err := net.resolve_ip4(host)
	if err != nil {
		fmt.eprintf("Failed to resolve server address '%s': %v\n", host, err)
		return {}, false
	}
	resolved.port = int(port)
	return resolved, true
}
