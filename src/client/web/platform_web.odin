package main

// Browser platform backend: a canvas (id "openfall") filling the page, its
// input through odin.js's events, and the page's own frame callback in place
// of a loop (see the contract at the top of src/client/main_client.odin). The
// GPU side is WebGPU (client_renderer.odin beside this file).

import "core:strconv"
import "core:sys/wasm/js"

CANVAS_ID :: "openfall"

// web/openfall.js. Pointer lock and mouse travel go through it because
// odin.js has no pointer lock, and rounds movement to whole pixels.
foreign import page_js "openfall_page"

@(default_calling_convention = "contextless")
foreign page_js {
	page_pointer_lock :: proc(lock: bool) ---
	page_pointer_locked :: proc() -> bool ---
	page_take_look :: proc(delta: ^[2]f32) ---
	page_ready :: proc() ---
	page_failed :: proc(reason: string) ---
}

@(private = "file")
Platform :: struct {
	width, height: i32,
	frame_seconds: f64,
	mouse_locked:  bool,
	max_ratio:     f64,   // most canvas pixels per CSS pixel
	ratio:         f64,   // how many there are
}

@(private = "file")
platform: Platform

// Returns at once: the browser calls step() for every frame after this.
platform_run :: proc(title: cstring, width, height: i32) {
	// Every pixel is ray-traced, so a high-density screen's extra pixels cost
	// more than they show. SCALE in the page's address overrides it.
	platform.max_ratio = 1
	buf: [16]u8
	if v, ok := strconv.parse_f64(host_env(buf[:], "SCALE")); ok && v >= 0.25 && v <= 4 {
		platform.max_ratio = v
	}
	platform_resize()

	js.add_window_event_listener(.Key_Down, nil, on_key)
	js.add_window_event_listener(.Key_Up, nil, on_key)
	js.add_event_listener(CANVAS_ID, .Mouse_Down, nil, on_mouse_button)
	js.add_event_listener(CANVAS_ID, .Mouse_Move, nil, on_mouse_move)
	js.add_window_event_listener(.Mouse_Up, nil, on_mouse_button)
	js.add_event_listener(CANVAS_ID, .Context_Menu, nil, proc(e: js.Event) { js.event_prevent_default() })
	js.add_window_event_listener(.Focus, nil, proc(e: js.Event) { input_on_focus(true) })
	js.add_window_event_listener(.Blur, nil, proc(e: js.Event) { input_on_focus(false) })

	client_init()
}

@(export)
step :: proc(dt: f64) -> bool {
	platform.frame_seconds = dt
	platform_resize()
	platform_poll_pointer()
	client_frame()
	free_all(context.temp_allocator)
	return true
}

// The page is going away (web/openfall.js): the browser's closed window.
@(export)
client_leave :: proc() {
	network_client_send_leave(&game_client.network)
}

platform_frame_duration :: proc() -> f64 {
	return platform.frame_seconds
}

platform_mouse_locked :: proc() -> bool {
	return platform.mouse_locked
}

// A request to lock is only a request: the browser grants it to a recent
// click, a moment later, and platform_poll_pointer notices.
platform_lock_mouse :: proc(lock: bool) {
	if !lock {
		platform.mouse_locked = false
	}
	page_pointer_lock(lock)
}

// The canvas's drawing buffer in pixels.
platform_pixel_size :: proc() -> (width, height: i32) {
	return platform.width, platform.height
}

@(private = "file")
platform_resize :: proc() {
	rect := js.get_bounding_client_rect(CANVAS_ID)
	ratio := min(js.device_pixel_ratio(), platform.max_ratio)
	platform.ratio = ratio
	w := i32(max(rect.width * ratio, 1))
	h := i32(max(rect.height * ratio, 1))
	if w != platform.width || h != platform.height {
		platform.width, platform.height = w, h
		js.set_element_key_f64(CANVAS_ID, "width", f64(w))
		js.set_element_key_f64(CANVAS_ID, "height", f64(h))
	}
}

@(private = "file")
platform_poll_pointer :: proc() {
	locked := page_pointer_locked()
	if platform.mouse_locked && !locked {
		// The browser keeps the Esc that ends a pointer lock to itself, so
		// losing the lock without having asked to is that key press.
		input_on_key(.Escape, true, false)
	}
	platform.mouse_locked = locked
	look: [2]f32
	page_take_look(&look)
	if look != {} {
		input_on_mouse_move(input.mouse_x, input.mouse_y, look.x, look.y)
	}
}

@(private = "file")
on_mouse_button :: proc(e: js.Event) {
	m := e.data.mouse
	button: Mouse_Button
	switch m.button {
	case 0: button = .Left
	case 1: button = .Middle
	case 2: button = .Right
	case: return
	}
	x, y := canvas_pixel(m.offset)
	input_on_mouse_button(button, e.kind == .Mouse_Down, x, y)
}

// Where the pointer is, for the menus. Looking around is page_take_look's.
@(private = "file")
on_mouse_move :: proc(e: js.Event) {
	x, y := canvas_pixel(e.data.mouse.offset)
	input_on_mouse_move(x, y, 0, 0)
}

// A place on the page, which counts in CSS pixels, in pixels of the canvas.
@(private = "file")
canvas_pixel :: proc(offset: [2]i64) -> (x, y: f32) {
	return f32(f64(offset.x) * platform.ratio), f32(f64(offset.y) * platform.ratio)
}

@(private = "file")
on_key :: proc(e: js.Event) {
	k := e.data.key
	down := e.kind == .Key_Down
	key, bound := web_key(k.code)
	if bound {
		input_on_key(key, down, k.repeat)
		// Tab, Space, Backspace and Ctrl shortcuts belong to the game here.
		js.event_prevent_default()
	}
	// Typed text for the name field: a key that makes one character.
	if down && !k.ctrl && !k.meta && len(k.key) == 1 {
		input_on_char(u32(k.key[0]))
	}
}

// Physical key positions, as in platform_sdl.odin. Q is a second crouch: a
// page cannot stop Ctrl+W from closing its tab, and sliding forward is that.
@(private = "file")
web_key :: proc(code: string) -> (key: Key, ok: bool) {
	switch code {
	case "KeyW": return .W, true
	case "KeyA": return .A, true
	case "KeyS": return .S, true
	case "KeyD": return .D, true
	case "ShiftLeft", "ShiftRight": return .Shift, true
	case "ControlLeft", "ControlRight", "KeyQ": return .Ctrl, true
	case "Tab": return .Tab, true
	case "Enter", "NumpadEnter": return .Enter, true
	case "Backspace": return .Backspace, true
	case "Space": return .Space, true
	case "Escape": return .Escape, true
	case "KeyE": return .E, true
	case "KeyF": return .F, true
	case "KeyG": return .G, true
	case "KeyZ": return .Z, true
	case "KeyX": return .X, true
	case "KeyC": return .C, true
	}
	if len(code) == 6 && code[:5] == "Digit" && code[5] >= '1' && code[5] <= '9' {
		return Key(int(Key.Num_1) + int(code[5] - '1')), true
	}
	return {}, false
}
