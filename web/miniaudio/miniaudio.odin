package miniaudio

// The part of vendor:miniaudio that sfx/ uses, for the browser build, where
// the C library cannot be linked. build_web.sh stages sfx/ with its import
// pointed here, so the sound scripts and the playback bank are the desktop's
// own source.
//
// The generators and the filter are miniaudio's arithmetic, so a script renders
// what it does on the desktop. Playback is Web Audio's, in web/openfall.js:
// each voice is a buffer source behind a gain and, if placed, a panner with
// the same inverse falloff.

import "core:math"

foreign import audio_js "openfall_audio"

@(default_calling_convention = "contextless", private)
foreign audio_js {
	audio_open :: proc() -> u32 ---   // the sample rate, 0 if there is no sound
	audio_close :: proc() ---
	audio_listener :: proc(pos, forward, up: ^[3]f32, cone_inner, cone_gain: f32) ---
	voice_start :: proc(frames: []f32, channels, rate: u32, volume: f32, placed: bool, x, y, z, min_dist, max_dist, rolloff: f32) -> i32 ---   // 0 if it cannot play
	voice_done :: proc(id: i32) -> bool ---
	voice_stop :: proc(id: i32) ---
}

result :: enum i32 {
	SUCCESS = 0,
	ERROR   = -1,
}

format :: enum i32 {
	unknown, u8, s16, s24, s32, f32,
}

// ---------------------------------------------------------------------------
// Generators

waveform_type :: enum i32 {
	sine, square, triangle, sawtooth,
}

waveform_config :: struct {
	sampleRate: u32,
	type:       waveform_type,
	amplitude:  f64,
	frequency:  f64,
}

waveform :: struct {
	config:  waveform_config,
	advance: f64,
	time:    f64,
}

waveform_config_init :: proc(format: format, channels, sampleRate: u32, type: waveform_type, amplitude, frequency: f64) -> waveform_config {
	return {sampleRate, type, amplitude, frequency}
}

waveform_init :: proc(config: ^waveform_config, w: ^waveform) -> result {
	w^ = {config = config^}
	return waveform_set_frequency(w, config.frequency)
}

waveform_uninit :: proc(w: ^waveform) {}

waveform_set_frequency :: proc(w: ^waveform, frequency: f64) -> result {
	w.config.frequency = frequency
	w.advance = frequency / f64(w.config.sampleRate)
	return .SUCCESS
}

waveform_read_pcm_frames :: proc(w: ^waveform, frames_out: rawptr, frame_count: u64, frames_read: ^u64) -> result {
	out := ([^]f32)(frames_out)
	for i in 0 ..< int(frame_count) {
		f := w.time - math.trunc(w.time)
		s: f64
		switch w.config.type {
		case .sine:     s = math.sin(math.TAU * w.time)
		case .square:   s = f < 0.5 ? 1 : -1
		case .triangle: s = 2 * abs(2 * (f - 0.5)) - 1
		case .sawtooth: s = 2 * (f - 0.5)
		}
		out[i] = f32(s * w.config.amplitude)
		w.time += w.advance
	}
	if frames_read != nil {
		frames_read^ = frame_count
	}
	return .SUCCESS
}

noise_type :: enum i32 {
	white,
}

noise_config :: struct {
	seed:      i32,
	amplitude: f64,
}

noise :: struct {
	state:     i32,
	amplitude: f64,
}

noise_config_init :: proc(format: format, channels: u32, type: noise_type, seed: i32, amplitude: f64) -> noise_config {
	return {seed, amplitude}
}

noise_init :: proc(config: ^noise_config, allocation_callbacks: rawptr, n: ^noise) -> result {
	n^ = {state = config.seed != 0 ? config.seed : 4321, amplitude = config.amplitude}
	return .SUCCESS
}

noise_uninit :: proc(n: ^noise, allocation_callbacks: rawptr) {}

noise_read_pcm_frames :: proc(n: ^noise, frames_out: rawptr, frame_count: u64, frames_read: ^u64) -> result {
	out := ([^]f32)(frames_out)
	for i in 0 ..< int(frame_count) {
		// miniaudio's generator, its 32-bit overflow included: that is what
		// makes the values swing both ways.
		n.state = (48271 * n.state) % 2147483647
		out[i] = f32(f64(n.state) / 0x7FFFFFFF * n.amplitude)
	}
	if frames_read != nil {
		frames_read^ = frame_count
	}
	return .SUCCESS
}

// ---------------------------------------------------------------------------
// Biquad filter, one channel (transposed direct form II)

biquad_config :: struct {
	b0, b1, b2, a0, a1, a2: f64,
}

biquad :: struct {
	b0, b1, b2, a1, a2: f32,
	r1, r2:             f32,
}

biquad_config_init :: proc(format: format, channels: u32, b0, b1, b2, a0, a1, a2: f64) -> biquad_config {
	return {b0, b1, b2, a0, a1, a2}
}

biquad_init :: proc(config: ^biquad_config, allocation_callbacks: rawptr, bq: ^biquad) -> result {
	bq^ = {}
	return biquad_reinit(config, bq)
}

// New coefficients, same history, so a sweep does not click.
biquad_reinit :: proc(config: ^biquad_config, bq: ^biquad) -> result {
	if config.a0 == 0 {
		return .ERROR
	}
	bq.b0 = f32(config.b0 / config.a0)
	bq.b1 = f32(config.b1 / config.a0)
	bq.b2 = f32(config.b2 / config.a0)
	bq.a1 = f32(config.a1 / config.a0)
	bq.a2 = f32(config.a2 / config.a0)
	return .SUCCESS
}

biquad_uninit :: proc(bq: ^biquad, allocation_callbacks: rawptr) {}

biquad_process_pcm_frames :: proc(bq: ^biquad, frames_out, frames_in: rawptr, frame_count: u64) -> result {
	out, src := ([^]f32)(frames_out), ([^]f32)(frames_in)
	for i in 0 ..< int(frame_count) {
		x := src[i]
		y := bq.b0 * x + bq.r1
		bq.r1 = bq.b1 * x - bq.a1 * y + bq.r2
		bq.r2 = bq.b2 * x - bq.a2 * y
		out[i] = y
	}
	return .SUCCESS
}

// ---------------------------------------------------------------------------
// Engine and voices

engine :: struct {
	rate:             u32,
	pos, forward, up: [3]f32,
}

engine_init :: proc(config: rawptr, e: ^engine) -> result {
	e^ = {rate = audio_open(), forward = {0, 1, 0}, up = {0, 0, 1}}
	return e.rate > 0 ? .SUCCESS : .ERROR
}

engine_uninit :: proc(e: ^engine) {
	audio_close()
}

engine_get_sample_rate :: proc(e: ^engine) -> u32 {
	return e.rate
}

engine_listener_set_world_up :: proc(e: ^engine, index: u32, x, y, z: f32) {
	e.up = {x, y, z}
}

engine_listener_set_direction :: proc(e: ^engine, index: u32, x, y, z: f32) {
	e.forward = {x, y, z}
}

engine_listener_set_position :: proc(e: ^engine, index: u32, x, y, z: f32) {
	e.pos = {x, y, z}
}

engine_listener_get_position :: proc(e: ^engine, index: u32) -> [3]f32 {
	return e.pos
}

// The last of the four calls sfx.set_listener makes, so the page hears of all
// of them here at once. The outer angle is always the full circle.
engine_listener_set_cone :: proc(e: ^engine, index: u32, inner, outer, outer_gain: f32) {
	audio_listener(&e.pos, &e.forward, &e.up, inner, outer_gain)
}

audio_buffer_config :: struct {
	channels:     u32,
	sampleRate:   u32,
	sizeInFrames: u64,
	data:         rawptr,
}

// Borrows the caller's frames: voice_start copies them, before the bank could
// free them.
audio_buffer :: struct {
	config: audio_buffer_config,
}

data_source :: audio_buffer

audio_buffer_config_init :: proc(format: format, channels: u32, size_in_frames: u64, data: rawptr, allocation_callbacks: rawptr) -> audio_buffer_config {
	return {channels = channels, sizeInFrames = size_in_frames, data = data}
}

audio_buffer_init_copy :: proc(config: ^audio_buffer_config, b: ^audio_buffer) -> result {
	b.config = config^
	return .SUCCESS
}

audio_buffer_uninit :: proc(b: ^audio_buffer) {}

sound_flag :: enum u32 {
	NO_PITCH,
	NO_SPATIALIZATION,
}
sound_flags :: bit_set[sound_flag; u32]

attenuation_model :: enum i32 {
	none, inverse, linear, exponential,
}

sound :: struct {
	source:                      ^audio_buffer,
	placed:                      bool,
	volume:                      f32,
	pos:                         [3]f32,
	min_dist, max_dist, rolloff: f32,
	voice:                       i32,
}

sound_init_from_data_source :: proc(e: ^engine, source: ^data_source, flags: sound_flags, group: rawptr, s: ^sound) -> result {
	s^ = {source = source, placed = .NO_SPATIALIZATION not_in flags, volume = 1, min_dist = 1, max_dist = max(f32), rolloff = 1}
	return .SUCCESS
}

sound_uninit :: proc(s: ^sound) {
	if s.voice != 0 {
		voice_stop(s.voice)
		s.voice = 0
	}
}

sound_set_volume :: proc(s: ^sound, volume: f32) { s.volume = volume }
sound_set_attenuation_model :: proc(s: ^sound, model: attenuation_model) {}   // always inverse
sound_set_min_distance :: proc(s: ^sound, d: f32) { s.min_dist = d }
sound_set_max_distance :: proc(s: ^sound, d: f32) { s.max_dist = d }
sound_set_rolloff :: proc(s: ^sound, rolloff: f32) { s.rolloff = rolloff }
sound_set_doppler_factor :: proc(s: ^sound, factor: f32) {}                   // always none
sound_set_position :: proc(s: ^sound, x, y, z: f32) { s.pos = {x, y, z} }

sound_start :: proc(s: ^sound) -> result {
	c := &s.source.config
	frames := ([^]f32)(c.data)[:int(c.sizeInFrames) * int(c.channels)]
	s.voice = voice_start(frames, c.channels, c.sampleRate, s.volume, s.placed, s.pos.x, s.pos.y, s.pos.z, s.min_dist, s.max_dist, s.rolloff)
	return s.voice != 0 ? .SUCCESS : .ERROR
}

sound_at_end :: proc(s: ^sound) -> b32 {
	return b32(s.voice == 0 || voice_done(s.voice))
}
