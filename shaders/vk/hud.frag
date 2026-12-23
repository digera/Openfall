#version 450

// Colours one interface quad (see hud.vert). Every edge is a signed distance
// in pixels, so shapes are antialiased at any size without multisampling. The
// numbers of the kinds and icons are Ui_Kind and Ui_Icon in
// src/client/ui_draw.odin.

// The glyph atlas: one byte of coverage per texel, four to a uint. Glyphs are
// rasterised at the size they are drawn, so a texel is a pixel and nothing is
// ever filtered.
const int ATLAS_W = 2048;
layout(std430, set = 0, binding = 2) readonly buffer Ui_Atlas {
    uint atlas[];
};

layout(location = 0) in vec2 pos;
layout(location = 1) flat in vec2 half_size;
layout(location = 2) flat in vec4 shape;
layout(location = 3) flat in vec4 color;
layout(location = 4) flat in vec4 color2;
layout(location = 5) flat in uint kind;
layout(location = 6) flat in float param;
layout(location = 0) out vec4 frag_color;   // premultiplied by alpha

const float TAU = 6.2831853;

float cover(float d) {
    return clamp(0.5 - d, 0.0, 1.0);
}

// A box with its corners cut off at 45 degrees.
float sd_cut_box(vec2 p, vec2 b, float cut) {
    p = abs(p) - b;
    float box = max(p.x, p.y);
    return max(box, (p.x + p.y + cut) * 0.70710678);
}

float sd_box(vec2 p, vec2 b) {
    vec2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float sd_line(vec2 p, vec2 a, vec2 b) {
    vec2 ab = b - a;
    vec2 ap = p - a;
    return length(ap - ab * clamp(dot(ap, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0));
}

// Turns clockwise from straight up, 0 to 1.
float turn(vec2 p) {
    return fract(atan(p.x, -p.y) / TAU);
}

float glyph_texel(ivec2 t, ivec2 size) {
    if (any(lessThan(t, ivec2(0))) || any(greaterThanEqual(t, size))) {
        return 0.0;
    }
    ivec2 a = ivec2(shape.xy) + t;
    int at = a.y * ATLAS_W + a.x;
    return float((atlas[at >> 2] >> uint((at & 3) * 8)) & 0xFFu) / 255.0;
}

// ---- Icons: in a square from -1 to 1, y down. ----

float bolt_shape(vec2 p) {
    float d = sd_line(p, vec2(0.28, -0.85), vec2(-0.26, 0.04));
    d = min(d, sd_line(p, vec2(-0.26, 0.04), vec2(0.24, 0.0)));
    return min(d, sd_line(p, vec2(0.24, 0.0), vec2(-0.22, 0.85)));
}

float chevron(vec2 p, float y) {
    return min(sd_line(p, vec2(-0.42, y + 0.36), vec2(0.0, y)), sd_line(p, vec2(0.0, y), vec2(0.42, y + 0.36)));
}

float drop_shape(vec2 p) {
    float d = length(p - vec2(0.0, 0.2)) - 0.46;
    float k = clamp((p.y + 0.72) / 0.92, 0.0, 1.0);
    float cone = p.y > 0.2 ? 1.0 : max(abs(p.x) - 0.44 * k * k - 0.02, -0.72 - p.y);
    return min(d, cone);
}

float cross_shape(vec2 p, float r, float w) {
    return min(sd_box(p, vec2(r, w)), sd_box(p, vec2(w, r)));
}

float icon(uint id, vec2 p) {
    switch (id) {
    case 0u: {  // missile: a bolt with a wake
        float d = length(p - vec2(0.42, -0.42)) - 0.27;
        d = min(d, sd_line(p, vec2(0.02, -0.02), vec2(-0.7, 0.7)) - 0.09);
        d = min(d, sd_line(p, vec2(0.0, -0.44), vec2(-0.46, 0.02)) - 0.06);
        return min(d, sd_line(p, vec2(0.44, 0.0), vec2(-0.02, 0.46)) - 0.06);
    }
    case 1u: {  // orb: a core in a shell
        float r = length(p);
        return min(r - 0.36, abs(r - 0.7) - 0.085);
    }
    case 2u: {  // lance: a long blade
        vec2 q = vec2(p.x + p.y, p.x - p.y) * 0.70710678;
        q.x = abs(q.x);
        float blade = (q.x * 0.95 + abs(q.y - 0.12) * 0.3 - 0.2) * 0.95;
        return min(blade, sd_box(q - vec2(0.0, -0.52), vec2(0.3, 0.055)));
    }
    case 3u: {  // call lightning: a bolt striking the ground
        float d = bolt_shape(p * 1.18 + vec2(0.0, 0.2)) * 0.85 - 0.1;
        return min(d, abs(length(p * vec2(1.0, 2.6) - vec2(0.0, 1.9)) - 0.62) * 0.55 - 0.06);
    }
    case 4u: {  // thunderbolt: a beam that arcs
        float d = sd_line(p, vec2(-0.85, 0.12), vec2(-0.3, -0.16));
        d = min(d, sd_line(p, vec2(-0.3, -0.16), vec2(0.02, 0.18)));
        d = min(d, sd_line(p, vec2(0.02, 0.18), vec2(0.85, -0.12))) - 0.1;
        d = min(d, sd_line(p, vec2(-0.02, -0.3), vec2(0.52, -0.68)) - 0.06);
        return min(d, sd_line(p, vec2(-0.1, 0.42), vec2(0.4, 0.72)) - 0.06);
    }
    case 5u: {  // gust: chevrons going up
        return min(min(chevron(p, -0.72), chevron(p, -0.24)), chevron(p, 0.24)) - 0.1;
    }
    case 6u: {  // stamina to mana
        float d = chevron(p - vec2(-0.5, -0.12), -0.12) - 0.09;
        d = min(d, chevron(p - vec2(-0.5, -0.12), 0.2) - 0.09);
        return min(d, drop_shape((p - vec2(0.42, 0.0)) * 1.25) * 0.8);
    }
    case 7u: {  // health to stamina
        float d = cross_shape(p - vec2(-0.44, 0.0), 0.4, 0.14);
        d = min(d, chevron(p - vec2(0.48, -0.12), -0.12) - 0.09);
        return min(d, chevron(p - vec2(0.48, -0.12), 0.2) - 0.09);
    }
    case 8u: return cross_shape(p, 0.7, 0.23);           // health, heal
    case 9u: return drop_shape(p);                        // mana
    case 10u: return min(chevron(p, -0.5), chevron(p, 0.06)) - 0.13;  // stamina
    case 11u: {  // ore: a cut stone
        vec2 q = abs(p);
        return max(q.x * 0.866 + q.y * 0.5, q.y) - 0.62;
    }
    case 12u: {  // lock
        float body = sd_box(p - vec2(0.0, 0.26), vec2(0.5, 0.4));
        vec2 q = p - vec2(0.0, -0.22);
        float ring = q.y > 0.0 ? abs(abs(q.x) - 0.32) - 0.09 : abs(length(q) - 0.32) - 0.09;
        return min(body, max(ring, p.y - 0.1));
    }
    }
    return 1.0;
}

void main() {
    vec4 c = color;
    float a = 0.0;

    switch (kind) {
    case 0u: {  // glyph. shape: atlas x y, width height. param: how dark an edge it gets
        ivec2 size = ivec2(shape.zw);
        ivec2 t = ivec2(floor(pos + vec2(size) * 0.5));
        a = glyph_texel(t, size) * color.a;
        if (param > 0.0) {
            float edge = max(max(glyph_texel(t + ivec2(1, 0), size), glyph_texel(t + ivec2(-1, 0), size)),
                             max(glyph_texel(t + ivec2(0, 1), size), glyph_texel(t + ivec2(0, -1), size)));
            edge = max(edge, glyph_texel(t + ivec2(-1, -2), size));
            edge *= param * color.a;
            float under = edge * (1.0 - a);
            frag_color = vec4(color.rgb * a, a + under);
            return;
        }
        break;
    }
    case 1u: {  // box, color above to color2 below. shape: cut, unused, side fade
        c = mix(color, color2, clamp(pos.y / max(half_size.y, 0.001) * 0.5 + 0.5, 0.0, 1.0));
        a = cover(sd_cut_box(pos, half_size, shape.x));
        if (shape.z > 0.0) {
            a *= smoothstep(0.0, shape.z, 1.0 - abs(pos.x) / half_size.x);
        }
        a *= c.a;
        break;
    }
    case 2u: {  // outline. shape: cut, thickness
        float d = sd_cut_box(pos, half_size, shape.x);
        a = cover(max(d, -d - shape.y)) * c.a;
        break;
    }
    case 3u: {  // ring. shape: thickness, start, sweep (turns)
        float outer = min(half_size.x, half_size.y) - 1.0;
        float d = abs(length(pos) - outer + shape.x * 0.5) - shape.x * 0.5;
        float along = fract(turn(pos) - shape.y);
        a = cover(d) * (along <= shape.z ? 1.0 : 0.0) * c.a;
        break;
    }
    case 4u: {  // what is left of a cooldown, as a wedge of a box. shape: cut. param: fraction left
        float inside = turn(pos) >= 1.0 - param ? 1.0 : 0.0;
        a = cover(sd_cut_box(pos, half_size, shape.x)) * inside * c.a;
        break;
    }
    case 5u: {  // icon. shape: which
        float r = min(half_size.x, half_size.y);
        a = cover(icon(uint(shape.x), pos / r) * r) * c.a;
        break;
    }
    case 6u: {  // line. shape: both ends from the centre. param: thickness
        a = cover(sd_line(pos, shape.xy, shape.zw) - param * 0.5) * c.a;
        break;
    }
    }
    frag_color = vec4(c.rgb * a, a);
}
