#version 450
#extension GL_GOOGLE_include_directive : require

// The interface: one instanced quad per glyph or shape, drawn as a 4-vertex
// strip. src/client/ui_draw.odin builds them.

#include "push.glsl"

struct Quad {
    vec4 rect;     // x0 y0 x1 y1 in pixels from the viewport's top left corner
    vec4 shape;    // depends on kind, see hud.frag
    uint color;    // RGBA8
    uint color2;   // RGBA8
    uint kind;
    float param;
};

layout(std430, set = 0, binding = 0) readonly buffer Ui_Quads {
    Quad quads[];
};

layout(location = 0) out vec2 pos;            // pixels from the quad's centre
layout(location = 1) flat out vec2 half_size;
layout(location = 2) flat out vec4 shape;
layout(location = 3) flat out vec4 color;
layout(location = 4) flat out vec4 color2;
layout(location = 5) flat out uint kind;
layout(location = 6) flat out float param;

void main() {
    Quad q = quads[gl_InstanceIndex];
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    vec2 px = mix(q.rect.xy, q.rect.zw, corner);
    gl_Position = vec4(px / pc.hud.xy * 2.0 - 1.0, 0.0, 1.0);
    half_size = (q.rect.zw - q.rect.xy) * 0.5;
    pos = (corner * 2.0 - 1.0) * half_size;
    shape = q.shape;
    color = unpackUnorm4x8(q.color);
    color2 = unpackUnorm4x8(q.color2);
    kind = q.kind;
    param = q.param;
}
