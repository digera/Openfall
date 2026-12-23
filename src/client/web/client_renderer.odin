package main

// WebGPU renderer for the browser: the same three passes as the Vulkan one
// (src/client/vk/client_renderer.odin), from the same shaders translated to
// WGSL (shaders/web/compile.sh). A compute pass bakes the towers that changed
// into a 3D distance texture, a fullscreen triangle ray-traces the scene, and
// the interface's quads go on top.
//
// Everything drawn is decided in src/client (render_scene.odin, hud.odin).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:time"
import "vendor:wgpu"

// shaders/vk/push.glsl; a uniform buffer here, WebGPU having no push constants.
@(private = "file")
Push :: struct {
	eye_hw:   [4]f32,
	right_hh: [4]f32,
	up:       [4]f32,
	forward:  [4]f32,
	hud:      [4]f32,
}
#assert(size_of(Push) == 80)

TOWER_GRID_FORMAT :: wgpu.TextureFormat.RGBA16Float
TOWER_BAKE_GROUP  :: 4     // local_size in tower_bake.comp
BAKE_PUSH_STRIDE  :: 256   // the least a dynamic uniform offset may step by
#assert(TOWER_GRID_XY % TOWER_BAKE_GROUP == 0 && TOWER_GRID_Z % TOWER_BAKE_GROUP == 0)

Client_Renderer :: struct {
	ready:          bool,   // the device has arrived and every pipeline is compiled
	instance:       wgpu.Instance,
	surface:        wgpu.Surface,
	adapter:        wgpu.Adapter,
	device:         wgpu.Device,
	queue:          wgpu.Queue,
	config:         wgpu.SurfaceConfiguration,

	quads:          wgpu.Buffer,   // [UI_MAX_QUADS]Ui_Quad, binding 0
	records:        wgpu.Buffer,   // Scene_Records, binding 1
	atlas:          wgpu.Buffer,   // the glyph atlas, binding 2
	bake_input:     wgpu.Buffer,   // [MAX_PYLONS]Tower_Bake, binding 4
	push:           wgpu.Buffer,   // Push, binding 6
	bake_push:      wgpu.Buffer,   // one slot per tower, BAKE_PUSH_STRIDE apart, binding 7
	draw_group:     wgpu.BindGroup,
	bake_group:     wgpu.BindGroup,
	scene_pipeline: wgpu.RenderPipeline,
	hud_pipeline:   wgpu.RenderPipeline,
	bake_pipeline:  wgpu.ComputePipeline,

	scene:          Render_Scene,
	baked:          [MAX_PYLONS]Tower_Bake,   // what each slot of the grid currently holds
	baked_any:      bool,
}

SCENE_REF_VERT := #load("wgsl/scene_ref.vert.wgsl", string)
SCENE_REF_FRAG := #load("wgsl/scene_ref.frag.wgsl", string)
HUD_VERT       := #load("wgsl/hud.vert.wgsl", string)
HUD_FRAG       := #load("wgsl/hud.frag.wgsl", string)
TOWER_BAKE     := #load("wgsl/tower_bake.comp.wgsl", string)

@(private = "file")
renderer_ctx: runtime.Context

// The device arrives some frames later; nothing is drawn until it has.
client_renderer_init :: proc(r: ^Client_Renderer) {
	renderer_ctx = context
	r.instance = wgpu.CreateInstance(nil)
	r.surface = wgpu.InstanceCreateSurface(r.instance, &{
		nextInChain = &wgpu.SurfaceSourceCanvasHTMLSelector{
			sType    = .SurfaceSourceCanvasHTMLSelector,
			selector = "#" + CANVAS_ID,
		},
	})
	wgpu.InstanceRequestAdapter(r.instance, &{
		compatibleSurface = r.surface,
		powerPreference   = .HighPerformance,
	}, {callback = on_adapter, userdata1 = r})
}

@(private = "file")
on_adapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: wgpu.StringView, userdata1, userdata2: rawptr) {
	context = renderer_ctx
	r := (^Client_Renderer)(userdata1)
	if status != .Success || adapter == nil {
		page_failed("This browser offers no WebGPU graphics adapter.")
		return
	}
	r.adapter = adapter
	wgpu.AdapterRequestDevice(adapter, &{
		label = "openfall",
		uncapturedErrorCallbackInfo = {callback = on_gpu_error},
	}, {callback = on_device, userdata1 = r})
}

@(private = "file")
on_device :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: wgpu.StringView, userdata1, userdata2: rawptr) {
	context = renderer_ctx
	r := (^Client_Renderer)(userdata1)
	if status != .Success || device == nil {
		page_failed("The graphics device could not be opened.")
		return
	}
	r.device = device
	r.queue = wgpu.DeviceGetQueue(device)
	renderer_create(r)
}

// The ray tracer takes some browsers seconds to compile. The page keeps its
// loading note up until then, and the lobby is found meanwhile.
@(private = "file")
on_scene_pipeline :: proc "c" (status: wgpu.CreatePipelineAsyncStatus, pipeline: wgpu.RenderPipeline, message: wgpu.StringView, userdata1, userdata2: rawptr) {
	context = renderer_ctx
	r := (^Client_Renderer)(userdata1)
	@(static) failed: bool
	if status != .Success {
		// The browser's glue calls again with an empty pipeline after a failure.
		failed = true
		fmt.eprintfln("[WebGPU] scene pipeline: %s", message)
		page_failed("The graphics driver could not compile Openfall's shaders.")
		return
	}
	if failed {
		return
	}
	r.scene_pipeline = pipeline
	r.ready = true
	fmt.println("[Renderer] WebGPU ready")
	page_ready()
}

@(private = "file")
on_gpu_error :: proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: wgpu.StringView, userdata1, userdata2: rawptr) {
	context = renderer_ctx
	fmt.eprintfln("[WebGPU] %v: %s", type, message)
}

// The page's memory and its device go together, so there is nothing to undo.
client_renderer_shutdown :: proc(r: ^Client_Renderer) {
	r.ready = false
}

client_renderer_draw :: proc(r: ^Client_Renderer, gc: ^Game_Client) {
	if !r.ready {
		return
	}
	w, h := platform_pixel_size()
	if w <= 0 || h <= 0 {
		return
	}
	t0 := time.tick_now()
	if u32(w) != r.config.width || u32(h) != r.config.height {
		r.config.width, r.config.height = u32(w), u32(h)
		wgpu.SurfaceConfigure(r.surface, &r.config)
	}

	scene := &r.scene
	render_scene_build(scene, &gc.scene, gc, f32(w) / f32(h))
	ui_begin(f32(w), f32(h))
	client_hud_draw(gc)

	// The browser's glue fills in the texture and leaves the status at zero.
	surface := wgpu.SurfaceGetCurrentTexture(r.surface)
	if surface.texture == nil {
		return
	}
	defer wgpu.TextureRelease(surface.texture)
	target := wgpu.TextureCreateView(surface.texture, nil)
	defer wgpu.TextureViewRelease(target)

	v := &scene.view
	push := Push{
		eye_hw   = {v.eye.x, v.eye.y, v.eye.z, v.half_w},
		right_hh = {v.right.x, v.right.y, v.right.z, v.half_h},
		up       = {v.up.x, v.up.y, v.up.z, 0},
		forward  = {v.forward.x, v.forward.y, v.forward.z, 0},
		hud      = {f32(w), f32(h), 0, 0},
	}
	wgpu.QueueWriteBuffer(r.queue, r.push, 0, &push, size_of(Push))
	wgpu.QueueWriteBuffer(r.queue, r.records, 0, &scene.records, size_of(Scene_Records))
	if ui.count > 0 {
		wgpu.QueueWriteBuffer(r.queue, r.quads, 0, &ui.quads, uint(ui.count * size_of(Ui_Quad)))
	}
	if y0, y1 := ui_atlas_dirty_rows(); y1 > y0 {
		from := y0 * UI_ATLAS_W
		wgpu.QueueWriteBuffer(r.queue, r.atlas, u64(from), &ui_atlas_pixels()[from], uint((y1 - y0) * UI_ATLAS_W))
	}

	encoder := wgpu.DeviceCreateCommandEncoder(r.device, nil)
	defer wgpu.CommandEncoderRelease(encoder)
	renderer_bake_towers(r, encoder)

	pass := wgpu.CommandEncoderBeginRenderPass(encoder, &{
		colorAttachmentCount = 1,
		colorAttachments     = &wgpu.RenderPassColorAttachment{
			view       = target,
			loadOp     = .Clear,
			storeOp    = .Store,
			depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
			clearValue = {0.02, 0.02, 0.04, 1},
		},
	})
	wgpu.RenderPassEncoderSetBindGroup(pass, 0, r.draw_group)
	wgpu.RenderPassEncoderSetPipeline(pass, r.scene_pipeline)
	wgpu.RenderPassEncoderDraw(pass, 3, 1, 0, 0)
	if ui.count > 0 {
		wgpu.RenderPassEncoderSetPipeline(pass, r.hud_pipeline)
		wgpu.RenderPassEncoderDraw(pass, 4, u32(ui.count), 0, 0)
	}
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)

	commands := wgpu.CommandEncoderFinish(encoder, nil)
	defer wgpu.CommandBufferRelease(commands)
	wgpu.QueueSubmit(r.queue, {commands})
	wgpu.SurfacePresent(r.surface)

	frame_ms := f32(time.duration_milliseconds(time.tick_since(t0)))
	frame_stats_update(&gc.frame_stats, scene, gc, frame_ms, int(w), int(h))
}

// Re-bake the slot of every tower whose bumps are not the ones its slot was
// baked from, as the Vulkan renderer does.
@(private = "file")
renderer_bake_towers :: proc(r: ^Client_Renderer, encoder: wgpu.CommandEncoder) {
	pass: wgpu.ComputePassEncoder
	for i in 0 ..< MAX_PYLONS {
		bake := &r.scene.tower_bake[i]
		if r.baked_any && mem.compare_ptrs(bake, &r.baked[i], size_of(Tower_Bake)) == 0 {
			continue
		}
		if pass == nil {
			pass = wgpu.CommandEncoderBeginComputePass(encoder, nil)
			wgpu.ComputePassEncoderSetPipeline(pass, r.bake_pipeline)
		}
		wgpu.QueueWriteBuffer(r.queue, r.bake_input, u64(i * size_of(Tower_Bake)), bake, size_of(Tower_Bake))
		wgpu.ComputePassEncoderSetBindGroup(pass, 0, r.bake_group, {u32(i * BAKE_PUSH_STRIDE)})
		wgpu.ComputePassEncoderDispatchWorkgroups(pass, TOWER_GRID_XY / TOWER_BAKE_GROUP, TOWER_GRID_XY / TOWER_BAKE_GROUP, TOWER_GRID_Z / TOWER_BAKE_GROUP)
		r.baked[i] = bake^
	}
	if pass != nil {
		wgpu.ComputePassEncoderEnd(pass)
		wgpu.ComputePassEncoderRelease(pass)
	}
	r.baked_any = true
}

// ---------------------------------------------------------------------------

@(private = "file")
renderer_create :: proc(r: ^Client_Renderer) {
	d := r.device
	w, h := platform_pixel_size()
	// The shaders write gamma themselves, so not an sRGB format.
	r.config = {
		device      = d,
		usage       = {.RenderAttachment},
		format      = .BGRA8Unorm,
		width       = u32(max(w, 1)),
		height      = u32(max(h, 1)),
		presentMode = .Fifo,
		alphaMode   = .Opaque,
	}
	wgpu.SurfaceConfigure(r.surface, &r.config)

	buffer :: proc(r: ^Client_Renderer, size: int, usage: wgpu.BufferUsageFlags) -> wgpu.Buffer {
		return wgpu.DeviceCreateBuffer(r.device, &{usage = usage + {.CopyDst}, size = u64(size)})
	}
	r.quads = buffer(r, UI_MAX_QUADS * size_of(Ui_Quad), {.Storage})
	r.records = buffer(r, size_of(Scene_Records), {.Uniform})
	r.atlas = buffer(r, UI_ATLAS_BYTES, {.Storage})
	r.bake_input = buffer(r, size_of([MAX_PYLONS]Tower_Bake), {.Uniform})
	r.push = buffer(r, size_of(Push), {.Uniform})
	r.bake_push = buffer(r, MAX_PYLONS * BAKE_PUSH_STRIDE, {.Uniform})
	for i in 0 ..< MAX_PYLONS {
		slot := [4]i32{i32(i), TOWER_GRID_XY, 0, 0}
		wgpu.QueueWriteBuffer(r.queue, r.bake_push, u64(i * BAKE_PUSH_STRIDE), &slot, size_of(slot))
	}

	// Every tower's slot side by side along x.
	grid := wgpu.DeviceCreateTexture(d, &{
		usage         = {.TextureBinding, .StorageBinding},
		dimension     = ._3D,
		size          = {MAX_PYLONS * TOWER_GRID_XY, TOWER_GRID_XY, TOWER_GRID_Z},
		format        = TOWER_GRID_FORMAT,
		mipLevelCount = 1,
		sampleCount   = 1,
	})
	grid_view := wgpu.TextureCreateView(grid, nil)
	sampler := wgpu.DeviceCreateSampler(d, &{
		addressModeU  = .ClampToEdge,
		addressModeV  = .ClampToEdge,
		addressModeW  = .ClampToEdge,
		magFilter     = .Linear,
		minFilter     = .Linear,
		mipmapFilter  = .Nearest,
		maxAnisotropy = 1,
	})

	draw_entries := [?]wgpu.BindGroupLayoutEntry{
		{binding = 0, visibility = {.Vertex}, buffer = {type = .ReadOnlyStorage}},
		{binding = 1, visibility = {.Fragment}, buffer = {type = .Uniform}},
		{binding = 2, visibility = {.Fragment}, buffer = {type = .ReadOnlyStorage}},
		{binding = 3, visibility = {.Fragment}, texture = {sampleType = .Float, viewDimension = ._3D}},
		{binding = 6, visibility = {.Vertex}, buffer = {type = .Uniform}},
		{binding = 8, visibility = {.Fragment}, sampler = {type = .Filtering}},
	}
	draw_layout := wgpu.DeviceCreateBindGroupLayout(d, &{entryCount = len(draw_entries), entries = &draw_entries[0]})
	draw_group := [?]wgpu.BindGroupEntry{
		{binding = 0, buffer = r.quads, size = UI_MAX_QUADS * size_of(Ui_Quad)},
		{binding = 1, buffer = r.records, size = size_of(Scene_Records)},
		{binding = 2, buffer = r.atlas, size = UI_ATLAS_BYTES},
		{binding = 3, textureView = grid_view},
		{binding = 6, buffer = r.push, size = size_of(Push)},
		{binding = 8, sampler = sampler},
	}
	r.draw_group = wgpu.DeviceCreateBindGroup(d, &{layout = draw_layout, entryCount = len(draw_group), entries = &draw_group[0]})

	bake_entries := [?]wgpu.BindGroupLayoutEntry{
		{binding = 4, visibility = {.Compute}, buffer = {type = .Uniform}},
		{binding = 5, visibility = {.Compute}, storageTexture = {access = .WriteOnly, format = TOWER_GRID_FORMAT, viewDimension = ._3D}},
		{binding = 7, visibility = {.Compute}, buffer = {type = .Uniform, hasDynamicOffset = true}},
	}
	bake_layout := wgpu.DeviceCreateBindGroupLayout(d, &{entryCount = len(bake_entries), entries = &bake_entries[0]})
	bake_group := [?]wgpu.BindGroupEntry{
		{binding = 4, buffer = r.bake_input, size = size_of([MAX_PYLONS]Tower_Bake)},
		{binding = 5, textureView = grid_view},
		{binding = 7, buffer = r.bake_push, size = size_of([4]i32)},
	}
	r.bake_group = wgpu.DeviceCreateBindGroup(d, &{layout = bake_layout, entryCount = len(bake_group), entries = &bake_group[0]})

	draw_pipeline_layout := wgpu.DeviceCreatePipelineLayout(d, &{bindGroupLayoutCount = 1, bindGroupLayouts = &draw_layout})
	bake_pipeline_layout := wgpu.DeviceCreatePipelineLayout(d, &{bindGroupLayoutCount = 1, bindGroupLayouts = &bake_layout})
	r.hud_pipeline = draw_pipeline(r, "hud", draw_pipeline_layout, HUD_VERT, HUD_FRAG, .TriangleStrip, blended = true)
	r.bake_pipeline = wgpu.DeviceCreateComputePipeline(d, &{
		label   = "tower bake",
		layout  = bake_pipeline_layout,
		compute = {module = shader_module(r, "tower bake", TOWER_BAKE), entryPoint = "main"},
	})
	_ = draw_pipeline(r, "scene", draw_pipeline_layout, SCENE_REF_VERT, SCENE_REF_FRAG, .TriangleList, async = {callback = on_scene_pipeline, userdata1 = r})
}

@(private = "file")
shader_module :: proc(r: ^Client_Renderer, label, code: string) -> wgpu.ShaderModule {
	return wgpu.DeviceCreateShaderModule(r.device, &{
		label       = label,
		nextInChain = &wgpu.ShaderSourceWGSL{sType = .ShaderSourceWGSL, code = code},
	})
}

// A pipeline with no vertex input and no depth. A blended one writes colour
// already multiplied by its alpha. With `async`, the pipeline goes to its callback instead of being returned.
@(private = "file")
draw_pipeline :: proc(r: ^Client_Renderer, label: string, layout: wgpu.PipelineLayout, vert, frag: string, topology: wgpu.PrimitiveTopology, blended := false, async := wgpu.CreateRenderPipelineAsyncCallbackInfo{}) -> wgpu.RenderPipeline {
	over := wgpu.BlendComponent{operation = .Add, srcFactor = .One, dstFactor = .OneMinusSrcAlpha}
	blend := wgpu.BlendState{color = over, alpha = over}
	desc := wgpu.RenderPipelineDescriptor{
		label       = label,
		layout      = layout,
		vertex      = {module = shader_module(r, label, vert), entryPoint = "main"},
		fragment    = &{
			module      = shader_module(r, label, frag),
			entryPoint  = "main",
			targetCount = 1,
			targets     = &wgpu.ColorTargetState{format = r.config.format, blend = blended ? &blend : nil, writeMask = wgpu.ColorWriteMaskFlags_All},
		},
		primitive   = {topology = topology, cullMode = .None},
		multisample = {count = 1, mask = 0xFFFFFFFF},
	}
	if async.callback != nil {
		wgpu.DeviceCreateRenderPipelineAsync(r.device, &desc, async)
		return nil
	}
	return wgpu.DeviceCreateRenderPipeline(r.device, &desc)
}
