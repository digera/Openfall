package main

// WebSocket gateway: lets the browser client reach the dedicated server.
//
// A page cannot send UDP, so it sends each datagram as one binary WebSocket
// message. This process gives every page its own UDP socket and passes the
// payloads both ways unread, so the game server needs no change: a browser is
// one more endpoint, on this machine. It runs beside the server, behind a web
// server that holds the TLS certificate (docs/WEB.md).
//
//   GATEWAY_PORT   TCP port to listen on, loopback only (default 27016)
//   NEXUS_PORT     the game server's UDP port on this machine (default 27015)
//
// To the game server every page is this machine, so its limit on seats per
// address cannot see one visitor taking them all. That limit is kept here
// instead, by the address the web server gives in X-Forwarded-For. Without the
// header there is nothing to count by, and no limit.
//
// One thread and no blocking calls. Like the network it stands in for, it
// drops datagrams rather than queue them: a page whose connection has stalled
// is sent nothing until it has taken what it was already sent.

import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

MAX_CONNECTIONS  :: 32
MAX_PER_VISITOR  :: 4                     // MAX_SEATS_PER_ADDRESS in src/server/server.odin
MAX_DATAGRAM     :: 1400                  // MAX_PACKET_SIZE in src/network.odin
IN_BYTES         :: 8192                  // the most an unfinished request or frame can take
OUT_BYTES        :: 32768
OUT_STALLED      :: 12000                 // unsent bytes past which datagrams are dropped
REQUEST_TIMEOUT  :: 5 * time.Second       // to finish the upgrade request
IDLE_TIMEOUT     :: 20 * time.Second      // open, but the page has gone quiet

Connection :: struct {
	used:      bool,
	open:      bool,   // upgraded: frames from here on
	closing:   bool,   // drop once `out` has gone
	tcp:       net.TCP_Socket,
	udp:       net.UDP_Socket,
	proxied:   bool,         // comes from this machine, so its X-Forwarded-For is the web server's
	visitor:   net.Address,  // who that says it is; nil when it does not
	heard:     time.Tick,
	in_buf:    [IN_BYTES]u8,
	in_count:  int,
	out_buf:   [OUT_BYTES]u8,
	out_count: int,
}

connections: [MAX_CONNECTIONS]Connection

main :: proc() {
	listen_at := net.Endpoint{net.IP4_Loopback, env_port("GATEWAY_PORT", 27016)}
	game := net.Endpoint{net.IP4_Loopback, env_port("NEXUS_PORT", 27015)}

	listener, err := net.listen_tcp(listen_at)
	if err != nil {
		fmt.eprintfln("Could not listen on 127.0.0.1:%d: %v", listen_at.port, err)
		os.exit(1)
	}
	net.set_blocking(listener, false)
	fmt.printfln("WebSocket gateway: 127.0.0.1:%d to the game server on UDP %d", listen_at.port, game.port)

	for {
		busy := accept_one(listener)
		for &c in connections {
			if c.used && service(&c, game) {
				busy = true
			}
		}
		if !busy {
			time.sleep(time.Millisecond)
		}
	}
}

env_port :: proc(name: string, default: int) -> int {
	buf: [16]u8
	if port, ok := strconv.parse_int(os.get_env_buf(buf[:], name)); ok && port > 0 && port < 65536 {
		return port
	}
	return default
}

accept_one :: proc(listener: net.TCP_Socket) -> bool {
	client, from, err := net.accept_tcp(listener)
	if err != nil {
		return false
	}
	for &c in connections {
		if c.used {
			continue
		}
		udp, udp_err := net.make_bound_udp_socket(net.IP4_Loopback, 0)
		if udp_err != nil {
			break
		}
		net.set_blocking(client, false)
		net.set_blocking(udp, false)
		c.used, c.open, c.closing = true, false, false
		c.in_count, c.out_count = 0, 0
		c.tcp, c.udp = client, udp
		peer, v4 := from.address.(net.IP4_Address)
		c.proxied, c.visitor = v4 && peer[0] == 127, nil
		c.heard = time.tick_now()
		return true
	}
	net.close(client)
	return true
}

// Move whatever is ready on one connection. Returns whether anything did.
service :: proc(c: ^Connection, game: net.Endpoint) -> (busy: bool) {
	if !c.closing {
		n, err := net.recv_tcp(c.tcp, c.in_buf[c.in_count:])
		if n > 0 {
			busy = true
			c.in_count += n
			c.heard = time.tick_now()
			ok := c.open || upgrade(c)
			if ok && c.open {
				ok = read_frames(c, game)
			}
			// Nothing valid fills the buffer and still wants more.
			if !ok || c.in_count == len(c.in_buf) {
				c.closing = true
			}
		} else if err != .Would_Block {
			drop(c)
			return true
		}
	}

	if c.open && !c.closing {
		datagram: [MAX_DATAGRAM]u8
		for _ in 0 ..< 64 {
			n, from, err := net.recv_udp(c.udp, datagram[:])
			if err == .Would_Block {
				break
			}
			// Anything else, such as Windows reporting that the game server was
			// not there for an earlier datagram, is about one packet and not the
			// ones behind it.
			busy = true
			if err == nil && n > 0 && from == game && c.out_count < OUT_STALLED {
				queue_frame(c, 0x2, datagram[:n])
			}
		}
	}

	if c.out_count > 0 {
		sent, err := net.send_tcp(c.tcp, c.out_buf[:c.out_count])
		if sent > 0 {
			busy = true
			copy(c.out_buf[:], c.out_buf[sent:c.out_count])
			c.out_count -= sent
		}
		if err != nil && err != .Would_Block {
			drop(c)
			return true
		}
	}

	quiet := time.tick_since(c.heard)
	if (c.closing && c.out_count == 0) || quiet > (c.open ? IDLE_TIMEOUT : REQUEST_TIMEOUT) {
		drop(c)
		return true
	}
	return
}

drop :: proc(c: ^Connection) {
	net.close(c.tcp)
	net.close(c.udp)
	c.used = false
}

queue :: proc(c: ^Connection, bytes: []u8) {
	if c.out_count + len(bytes) <= len(c.out_buf) {
		copy(c.out_buf[c.out_count:], bytes)
		c.out_count += len(bytes)
	}
}

// ---------------------------------------------------------------------------
// The WebSocket protocol, RFC 6455: as much of it as whole, small messages need.

// Answer the HTTP request once all of it is here. False refuses the connection.
upgrade :: proc(c: ^Connection) -> bool {
	request := string(c.in_buf[:c.in_count])
	end := strings.index(request, "\r\n\r\n")
	if end < 0 {
		return true
	}
	key, forwarded: string
	rest := request[:end]
	for line in strings.split_lines_iterator(&rest) {
		colon := strings.index_byte(line, ':')
		if colon > 0 && strings.equal_fold(line[:colon], "Sec-WebSocket-Key") {
			key = strings.trim_space(line[colon + 1:])
		} else if colon > 0 && strings.equal_fold(line[:colon], "X-Forwarded-For") {
			forwarded = line[colon + 1:]
		}
	}
	if !strings.has_prefix(request, "GET ") || len(key) != 24 {
		refusal := "HTTP/1.1 426 Upgrade Required\r\nUpgrade: websocket\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
		queue(c, transmute([]u8)refusal)
		return false
	}
	if c.proxied {
		c.visitor = visitor_address(forwarded)
	}
	if visitor_full(c) {
		refusal := "HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
		queue(c, transmute([]u8)refusal)
		return false
	}

	hash: sha1.Context
	digest: [sha1.DIGEST_SIZE]u8
	magic := "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
	sha1.init(&hash)
	sha1.update(&hash, transmute([]u8)key)
	sha1.update(&hash, transmute([]u8)magic)
	sha1.final(&hash, digest[:])
	accept := base64.encode(digest[:])
	defer delete(accept)

	reply: [256]u8
	queue(c, transmute([]u8)fmt.bprintf(reply[:],
		"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", accept))
	consume(c, end + 4)
	c.open = true
	return true
}

// The visitor's address out of an X-Forwarded-For header, nil if there is none
// to be had. A proxy adds the address it heard from to the end of whatever the
// visitor sent, so only the last one is the web server's own word.
visitor_address :: proc(forwarded: string) -> net.Address {
	last := strings.trim_space(forwarded[strings.last_index_byte(forwarded, ',') + 1:])
	address := net.parse_address(last)
	// One household is given a whole /64 of IPv6 addresses, so that is what
	// counts as one. An IPv4 address in IPv6 dress has nothing in that half.
	if v6, ok := &address.(net.IP6_Address); ok && v6[0] != 0 {
		v6[4], v6[5], v6[6], v6[7] = 0, 0, 0, 0
	}
	return address
}

visitor_full :: proc(c: ^Connection) -> bool {
	if c.visitor == nil {
		return false
	}
	count := 0
	for &other in connections {
		if other.used && other.open && other.visitor == c.visitor {
			count += 1
		}
	}
	return count >= MAX_PER_VISITOR
}

// Pass on every whole frame that has arrived. False ends the connection.
read_frames :: proc(c: ^Connection, game: net.Endpoint) -> bool {
	for {
		b := c.in_buf[:c.in_count]
		if len(b) < 2 {
			return true
		}
		final, opcode, masked := b[0] & 0x80 != 0, b[0] & 0x0F, b[1] & 0x80 != 0
		size, header := int(b[1] & 0x7F), 6
		if size == 126 {
			if len(b) < 4 {
				return true
			}
			size, header = int(b[2]) << 8 | int(b[3]), 8
		}
		// A browser masks every frame and does not split ones this small. 127
		// marks an eight-byte length, which is past the limit whatever it says.
		if !final || !masked || size > MAX_DATAGRAM {
			return false
		}
		if len(b) < header + size {
			return true
		}
		mask, payload := b[header - 4:header], b[header:][:size]
		for &v, i in payload {
			v ~= mask[i & 3]
		}
		switch opcode {
		case 0x2:
			net.send_udp(c.udp, payload, game)
		case 0x8:
			queue_frame(c, 0x8, {})
			return false
		case 0x9:
			if size <= 125 {
				queue_frame(c, 0xA, payload)
			}
		case 0xA:
		case:
			return false
		}
		consume(c, header + size)
	}
}

queue_frame :: proc(c: ^Connection, opcode: u8, payload: []u8) {
	header := [4]u8{0x80 | opcode, u8(len(payload)), 0, 0}
	n := 2
	if len(payload) > 125 {
		header[1], header[2], header[3] = 126, u8(len(payload) >> 8), u8(len(payload))
		n = 4
	}
	if c.out_count + n + len(payload) > len(c.out_buf) {
		return
	}
	queue(c, header[:n])
	queue(c, payload)
}

consume :: proc(c: ^Connection, n: int) {
	copy(c.in_buf[:], c.in_buf[n:c.in_count])
	c.in_count -= n
}
