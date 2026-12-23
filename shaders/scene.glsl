#version 450
#extension GL_GOOGLE_include_directive : require
// The scene: one fullscreen fragment shader that ray-traces everything.
// shaders/vk/scene_ref.vert feeds it ray_origin and ray_dir.
// Analytic ray tracer for the Nexus Arena greybox.
// World = union of yaw-rotated boxes (walkable) minus solid cover boxes.
layout(binding=1) uniform fs_params {
    vec4 cam_data;          // xyz cam pos, w world time
    vec4 fx;                // x hurt, y flash, z local team, w cast pulse
    vec4 fx2;               // x hit marker, y dead, z match ended, w mend
    vec4 hand_pos;          // xyz hand orb position, w scale
    vec4 hand_cast;         // x spell render code being charged (0 = none), y charge 0..1
    vec4 floor_boxes[22];   // pairs: (center.xyz, sin yaw), (half.xyz, cos yaw)
    vec4 solid_boxes[30];   // pairs, same layout: the cover, not the crushers
    vec4 pylons[7];         // xyz base centre on the floor, w yaw
    vec4 pylon_shape[7];    // x height of the rock still up, y design radius, z noise seed, w ore kind it draws as
    vec4 pylon_bound[7];    // x 1 if there is rock to draw, y node radius, z outer radius, w remaining mass 0..1
    vec4 pylon_grid_min[7]; // xyz corner of this tower's slot of tower_grid, in the tower's own frame
    vec4 pylon_grid_size[7]; // xyz size of that slot in metres
    vec4 pylon_wounds[28];  // 4 per tower: xyz local scar centre, w radius (0 = none)
    vec4 minions[14];       // xyz feet pos, w = ore kind + 1 (0 = none)
    vec4 minion_fx[14];     // x yaw, y hp 0..1, z kind (1 fodder, 2 pusher, 3 heavy), w seed
    vec4 projectiles[12];   // xyz pos, w = type + radius
    vec4 proj_vel[12];      // xyz vel
    vec4 wisps[16];         // xyz pos, w = team + hp (0 = none)
    vec4 wisp_cast[16];     // xyz cast orb centre, w = spell render code (0 = not casting)
    vec4 wisp_aim[16];      // xyz aim direction (unit), w = charge 0..1
    vec4 robes[16];         // xyz hem ring centre, w = body yaw
    vec4 robe_waists[16];   // xyz waist ring centre, w = hem yaw (pleat twist)
    vec4 robe_fx[16];       // x flutter 0..1, y seconds since death, z haul 0..1, w dominant ore kind
    vec4 impacts[8];        // xyz pos, w = type + age (0 = none)
    vec4 lightning[4];      // xyz ground pos, w = life 1 -> 0 (0 = none)
    vec4 beams[4];          // xyz origin, w = spell render code (0 = none)
    vec4 beam_ends[4];      // xyz far end, w = 1 if it ends on a body
    vec4 beam_chains[8];    // xyz chain target, w = 1 valid; 2 per beam
    vec4 target_mark;       // xyz sticky target centre, w = 0 none, 1 hostile, 2 friendly
    vec4 pads[4];           // Gust runes: xyz centre on the floor, w = team + life 0..1 (0 = none)
    vec4 pick_a[5];         // pickaxes: xyz wrist (hand end of the handle), w size 0..1 (0 = none)
    vec4 pick_b[5];         // xyz neck (where the head sits), w team
    vec4 pick_c[5];         // xyz blade direction (unit; spike along it, butt against), w head heat 0..1
    vec4 view_right;        // xyz unit, w 1 / tangent of the half field of view that way
    vec4 view_up;           // same, up
    vec4 crushers[3];       // xyz centre on the floor, w the way the front faces
    vec4 crusher_fx[3];     // x roll speed 0..1, y how far they have turned, z team, w ore in the rolls (-1 = none)
    vec4 vacs[6];           // running vacuums: xyz mouth, w strength 0..1 (0 = none)
    vec4 vac_dir[6];        // xyz way it points, w team
    vec4 rocks[128];        // xyz centre, w radius
    vec4 rock_rot[128];     // unit quaternion, xyzw
    vec4 rock_fx[128];      // x ore, y shape, z seed, w glow 0..1
    vec4 rock_slabs[24];    // 6 per shape: x how far the face along ROCK_AXIS sits out, y the one against it
    uvec4 rock_tiles[576];   // per screen tile, a bit for every rock that may show in it
    uvec4 object_tiles[576]; // the same for every other object and glow, in the TILE_* fields below
    uvec4 light_tiles[576];  // and for every light that may reach what is seen in it
};

// Every tower's rock as signed distance, one slot per tower side by side along
// x. Baked by shaders/vk/tower_bake.comp when a tower changes.
// r: metres to the surface, negative inside. g: 1 bump, 0 last-stand core.
// b: how chewed the rock is, 0..1.
#ifdef WEB
// WebGPU keeps a texture and its sampler apart.
layout(binding=3) uniform texture3D tower_grid_tex;
layout(binding=8) uniform sampler tower_grid_sampler;
#define tower_grid sampler3D(tower_grid_tex, tower_grid_sampler)
#else
layout(binding=3) uniform sampler3D tower_grid;
#endif

in vec3 ray_origin;
in vec3 ray_dir;
out vec4 frag_color;

const int NFLOOR = 11;
const int NSOLID = 15;
const int NPYLON = 7;
const int NPAD = 4;

// The screen is cut into tiles, and the CPU works out what could show in each
// (src/client/render_tiles.odin), so a pixel only tests what is in its own.
// Whatever is drawn here has to stay inside the bounds given it there: a glow
// that reaches further comes out with a square corner cut off it.
const int TILES_X = 32;
const int TILES_Y = 18;

// Where each kind of thing has its bits in a tile's mask: the word, the first
// bit, and how many slots. A slot with nothing in it is not marked, but the
// loops still ask, so a mask is only ever a reason to skip something.
// Twins of the same names in src/client/render_tiles.odin.
const ivec3 TILE_WISPS     = ivec3(0, 0, 16);   // object_tiles
const ivec3 TILE_CASTS     = ivec3(0, 16, 16);
const ivec3 TILE_PROJ      = ivec3(1, 0, 12);
const ivec3 TILE_IMPACTS   = ivec3(1, 12, 8);
const ivec3 TILE_PICKS     = ivec3(1, 20, 5);
const ivec3 TILE_BEAMS     = ivec3(1, 25, 4);
const ivec3 TILE_HAND      = ivec3(1, 29, 1);
const ivec3 TILE_MARK      = ivec3(1, 30, 1);
const ivec3 TILE_MINIONS   = ivec3(2, 0, 14);
const ivec3 TILE_CRUSHERS  = ivec3(2, 14, 3);
const ivec3 TILE_VACS      = ivec3(2, 17, 6);
const ivec3 TILE_PADS      = ivec3(2, 23, 4);
const ivec3 TILE_LIGHTNING = ivec3(2, 27, 4);
const ivec3 TILE_PYLONS    = ivec3(3, 0, 7);    // the rock
const ivec3 TILE_ORE_GLOW  = ivec3(3, 7, 7);    // the light in the air round it

const ivec3 TILE_WISP_LIGHTS    = ivec3(0, 0, 16);   // light_tiles
const ivec3 TILE_CAST_LIGHTS    = ivec3(0, 16, 16);
const ivec3 TILE_PROJ_LIGHTS    = ivec3(1, 0, 12);
const ivec3 TILE_IMPACT_LIGHTS  = ivec3(1, 12, 8);
const ivec3 TILE_PYLON_LIGHTS   = ivec3(1, 20, 7);
const ivec3 TILE_BEAM_LIGHTS    = ivec3(1, 27, 4);
const ivec3 TILE_HAND_LIGHT     = ivec3(1, 31, 1);
const ivec3 TILE_CRUSHER_LIGHTS = ivec3(2, 0, 3);
const ivec3 TILE_PICK_LIGHTS    = ivec3(2, 3, 5);

// This pixel's own tile, looked up once at the top of main.
uvec4 rocks_here;
uvec4 objects_here;
uvec4 lights_here;

// The marked slots of one field, slot 0 in the lowest bit. Walked like this:
//   for (uint m = marked(objects_here, TILE_WISPS); m != 0u; m &= m - 1u) {
//       int i = findLSB(int(m));
uint marked(uvec4 mask, ivec3 field) {
    return (mask[field.x] >> uint(field.y)) & ((1u << uint(field.z)) - 1u);
}

const int MAT_NONE = 0;
const int MAT_WALL = 1;
const int MAT_FLOOR = 2;
const int MAT_SKY = 3;
const int MAT_SOLID = 4;
const int MAT_PYLON = 5;
const int MAT_WISP = 6;
const int MAT_PROJ = 7;
const int MAT_HAND = 8;
const int MAT_ROBE = 9;
const int MAT_CAST_ORB = 10;
const int MAT_ROCK = 11;
const int MAT_MINION = 12;
const int MAT_PICK = 13;
const int MAT_CRUSHER = 14;

const vec3 MOON_DIR = normalize(vec3(0.35, -0.55, 0.75));

#define WORLD_T (cam_data.w)

// ---------------------------------------------------------------------------
// Helpers

vec3 rot_z(vec3 v, float s, float c) {      // world -> box local
    return vec3(c * v.x + s * v.y, -s * v.x + c * v.y, v.z);
}
vec3 unrot_z(vec3 v, float s, float c) {    // box local -> world
    return vec3(c * v.x - s * v.y, s * v.x + c * v.y, v.z);
}

float hash13(vec3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

vec3 team_tint(float team) {
    if (team < 0.5) return vec3(0.78, 0.78, 0.84);
    if (team < 1.5) return vec3(1.00, 0.40, 0.30);
    if (team < 2.5) return vec3(0.38, 0.66, 1.00);
    return vec3(0.42, 0.95, 0.50);
}

vec3 team_core(float team) {
    if (team < 0.5) return vec3(0.95, 0.95, 1.00);
    if (team < 1.5) return vec3(1.00, 0.90, 0.72);
    if (team < 2.5) return vec3(0.84, 0.94, 1.00);
    return vec3(0.88, 1.00, 0.86);
}

// Must match GUST_PAD_RADIUS_M in src/gust_pads.odin.
const float PAD_RADIUS = 0.9;

// A Gust rune's wind: pale, with a breath of its caster's team in it. Wind
// before team, because anyone can ride it.
vec3 pad_tint(float team) {
    return mix(vec3(0.86, 0.95, 1.00), team_tint(team), 0.30);
}

// How lit a rune is: full for most of its life, guttering out over its last
// second (life is 0..1 of 5 s) so a rune about to vanish looks like it.
float pad_strength(float life) {
    return smoothstep(0.0, 0.2, life) * (0.85 + 0.15 * sin(WORLD_T * 7.0));
}

vec3 spell_tint(float type) {
    if (type < 1.5) return vec3(0.78, 0.46, 1.00);   // missile: violet
    if (type < 2.5) return vec3(0.52, 0.48, 1.00);   // orb: indigo
    if (type < 3.5) return vec3(1.00, 1.00, 1.00);   // blink
    if (type < 4.5) return vec3(0.50, 0.92, 1.00);   // frost: cyan
    if (type < 5.5) return vec3(0.82, 0.90, 1.00);   // lightning: white-blue
    if (type < 6.5) return vec3(0.62, 0.80, 1.00);   // thunderbolt: electric blue
    return vec3(0.50, 0.95, 0.65);                   // heal beam: soft green
}

// A beam that mends reads green where one that burns reads white-hot, so which
// of the two is lit on a teammate is clear from across a lane.
bool beam_mends(float type) { return type > 6.5; }

// Held rather than charged: the beams, Thunderbolt (6) and Friendly Heal (7).
// A beam reports a full charge for as long as it is lit, so anything keyed to a
// wind-up nearing its release -- the white flash at the top of one -- would be
// stuck on for a whole beam and would burn its colour out. There is no release
// to warn about: the beam is already happening.
//
// Keyed off the render code like beam_mends above, so a spell that changes
// between a held beam and a wind-up has to be moved in both.
bool spell_is_held(float type) { return type > 5.5; }

vec3 beam_core(float type) {
    return beam_mends(type) ? vec3(0.55, 1.00, 0.70) : vec3(0.95, 0.98, 1.00);
}

// The orb in the player's own hand. It idles in the team's light, and turns
// more and more into the charging spell's as the wind-up runs -- the same orb
// every opponent sees on this wisp (wisp_cast), seen from the inside, so the
// two must read as one object.
float hand_cast_blend() {
    return hand_cast.x < 0.5 ? 0.0 : (0.35 + 0.65 * hand_cast.y);
}

vec3 hand_tint() {
    return mix(team_tint(fx.z), spell_tint(hand_cast.x), hand_cast_blend());
}

vec3 hand_core() {
    return mix(team_core(fx.z), mix(spell_tint(hand_cast.x), vec3(1.0), 0.5), hand_cast_blend());
}

bool intersect_sphere(vec3 ro, vec3 rd, vec3 c, float r, float tmin, float tmax, out float t, out vec3 n) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    vec3 oc = ro - c;
    float b = dot(oc, rd);
    float h = b * b - dot(oc, oc) + r * r;
    // NOTE: every path below must stay NaN-free (no sqrt of negatives, no
    // normalize of zero). The HLSL backend flattens this control flow and a
    // NaN computed on a not-taken path can leak into the out params.
    float s = sqrt(max(h, 0.0));
    float t0 = -b - s;
    float t1 = -b + s;
    float tt = (t0 < tmin) ? t1 : t0;
    if (h < 0.0 || tt < tmin || tt > tmax) return false;
    t = tt;
    n = ((ro + rd * t) - c) / max(r, 1e-4);
    return true;
}

// Conservative bounding-sphere test: true if the ray could hit anything
// inside the sphere before tmax (including when the origin is inside).
bool bounds_hit(vec3 ro, vec3 rd, vec3 c, float r, float tmax) {
    vec3 oc = ro - c;
    float b = dot(oc, rd);
    float cc = dot(oc, oc) - r * r;
    if (cc < 0.0) return true;
    float h = b * b - cc;
    float t = -b - sqrt(max(h, 0.0));
    return h >= 0.0 && t > 0.0 && t < tmax;
}

// Ray against a capsule from pa to pb. Returns the distance, or -1 for a miss.
// NaN-free on every path, like intersect_sphere.
float capsule_hit(vec3 ro, vec3 rd, vec3 pa, vec3 pb, float r) {
    vec3 ba = pb - pa;
    vec3 oa = ro - pa;
    float baba = dot(ba, ba);
    float bard = dot(ba, rd);
    float baoa = dot(ba, oa);
    float rdoa = dot(rd, oa);
    float oaoa = dot(oa, oa);
    float a = max(baba - bard * bard, 1e-8);
    float b = baba * rdoa - baoa * bard;
    float c = baba * oaoa - baoa * baoa - r * r * baba;
    float h = b * b - a * c;
    if (h < 0.0) return -1.0;
    float t = (-b - sqrt(h)) / a;
    float y = baoa + t * bard;
    if (y > 0.0 && y < baba) return t;
    // The caps: a sphere at whichever end the body missed past.
    vec3 oc = (y <= 0.0) ? oa : ro - pb;
    float bb = dot(rd, oc);
    float hh = bb * bb - (dot(oc, oc) - r * r);
    return hh > 0.0 ? -bb - sqrt(hh) : -1.0;
}

vec3 capsule_normal(vec3 p, vec3 pa, vec3 pb, float r) {
    vec3 ba = pb - pa;
    vec3 pa_p = p - pa;
    float h = clamp(dot(pa_p, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
    return (pa_p - h * ba) / max(r, 1e-4);
}

// Pickaxes of light: a handle from the wrist to the neck, a spike out along
// the blade and a shorter, heavier butt behind it. Everything scales with
// the size, so a pick coming out of the hand grows from the wrist.
// part: 0 handle, 1 head.
bool pick_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx, out float part) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = 0;
    part = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_PICKS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        float s = pick_a[i].w;
        if (s < 0.01) continue;
        vec3 wr = pick_a[i].xyz;
        vec3 nk = pick_b[i].xyz;
        vec3 bl = pick_c[i].xyz;
        if (!bounds_hit(ro, rd, 0.5 * (wr + nk), 0.5 * length(nk - wr) + 0.18 * s, t)) continue;
        vec3 tip = nk + bl * (0.14 * s);
        vec3 butt = nk - bl * (0.06 * s);
        float r0 = 0.011 * s;
        float r1 = 0.010 * s;
        float r2 = 0.017 * s;
        float th = capsule_hit(ro, rd, wr, nk, r0);
        if (th > 0.02 && th < t) { t = th; n = capsule_normal(ro + rd * th, wr, nk, r0); idx = i; part = 0.0; hit = true; }
        th = capsule_hit(ro, rd, nk, tip, r1);
        if (th > 0.02 && th < t) { t = th; n = capsule_normal(ro + rd * th, nk, tip, r1); idx = i; part = 1.0; hit = true; }
        th = capsule_hit(ro, rd, butt, nk, r2);
        if (th > 0.02 && th < t) { t = th; n = capsule_normal(ro + rd * th, butt, nk, r2); idx = i; part = 1.0; hit = true; }
    }
    return hit;
}

bool intersect_ellipsoid(vec3 ro, vec3 rd, vec3 c, vec3 rad, float tmin, float tmax, out float t, out vec3 n) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    vec3 o = (ro - c) / rad;
    vec3 d = rd / rad;
    float a = dot(d, d);
    float b = dot(o, d);
    float cc = dot(o, o) - 1.0;
    float h = b * b - a * cc;
    // NaN-free on all paths (see intersect_sphere).
    float s = sqrt(max(h, 0.0));
    float ia = 1.0 / max(a, 1e-8);
    float t0 = (-b - s) * ia;
    float t1 = (-b + s) * ia;
    float tt = (t0 < tmin) ? t1 : t0;
    if (h < 0.0 || tt < tmin || tt > tmax) return false;
    t = tt;
    vec3 p = ro + rd * t;
    vec3 g = (p - c) / (rad * rad);
    n = g * inversesqrt(max(dot(g, g), 1e-12));
    return true;
}

// Soft glow from a point along the ray (closest approach), limited to [0, tmax].
float corona(vec3 ro, vec3 rd, float tmax, vec3 c, float radius) {
    vec3 oc = c - ro;
    float tca = dot(oc, rd);
    float t = clamp(tca, 0.04, tmax);
    vec3 off = (ro + rd * t) - c;
    float d2 = dot(off, off);
    if (d2 >= radius * radius * 9.0) return 0.0;   // past the falloff below
    float g = 1.0 - smoothstep(radius * 0.4, radius * 3.0, sqrt(d2));
    g *= g;
    float along = smoothstep(0.0, 0.15, t) * (1.0 - smoothstep(tmax - 0.4, tmax + 0.2, tca));
    return g * along;
}

// Can this pixel's ray come within `reach` of the segment from a to b? Errs
// toward yes. An effect built of many glows asks once and skips them all: most
// of the screen is nowhere near any given beam or bolt.
bool ray_near(vec3 ro, vec3 rd, vec3 a, vec3 b, float reach) {
    vec3 ab = b - a;
    vec3 oc = 0.5 * (a + b) - ro;
    float along = dot(oc, rd);
    float r = 0.5 * length(ab) + reach;
    if (dot(oc, oc) - along * along > r * r) return false;
    vec3 x = cross(rd, ab);
    float gap = dot(a - ro, x);
    return gap * gap <= reach * reach * dot(x, x) + 1e-5;
}

// Glow from a line segment (projectile trail).
float segment_glow(vec3 ro, vec3 rd, float tmax, vec3 a, vec3 b, float radius) {
    vec3 ab = b - a;
    vec3 w0 = ro - a;
    float bb = dot(rd, ab);
    float c = dot(ab, ab);
    float d = dot(rd, w0);
    float e = dot(ab, w0);
    float den = c - bb * bb;
    float s = (den > 1e-5) ? clamp((e - bb * d) / den, 0.0, 1.0) : 0.0;
    vec3 q = a + ab * s;
    float t = clamp(dot(q - ro, rd), 0.04, tmax);
    vec3 off = (ro + rd * t) - q;
    float d2 = dot(off, off);
    if (d2 >= radius * radius * 6.76) return 0.0;   // past the falloff below
    float g = 1.0 - smoothstep(radius * 0.3, radius * 2.6, sqrt(d2));
    g *= g;
    float along = 1.0 - smoothstep(tmax - 0.4, tmax + 0.2, dot(q - ro, rd));
    return g * along * (0.35 + 0.65 * s);
}

// Glow from a crackling arc between `a` and `b`: the straight segment broken
// into pieces whose joints wander off the line and re-roll thirty times a
// second. `amp` is how far a joint may stray, `radius` the core thickness.
vec3 arc_glow(vec3 ro, vec3 rd, float tmax, vec3 a, vec3 b, float radius, float amp, float seed) {
    vec3 ab = b - a;
    float len = length(ab);
    if (len < 0.05) return vec3(0.0);
    // The halo reaches 13 radii; a joint strays amp each way, plus the core.
    if (!ray_near(ro, rd, a, b, max(radius * 13.0, amp * 1.4143 + radius * 2.6))) return vec3(0.0);
    vec3 dir = ab / len;
    vec3 side = normalize(cross(dir, abs(dir.z) < 0.9 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0)));
    vec3 lift = cross(dir, side);
    float roll = floor(WORLD_T * 30.0) + seed * 13.0;
    const int N = 8;
    vec3 core = vec3(0.95, 0.98, 1.00);
    vec3 tint = vec3(0.45, 0.72, 1.00);
    vec3 sum = vec3(0.0);
    vec3 prev = a;
    for (int k = 1; k <= N; k++) {
        float f = float(k) / float(N);
        vec3 node = a + ab * f;
        if (k < N) {
            // Ends stay pinned so the arc always leaves the hand and lands
            // on the mark; the middle is where it wanders.
            float sway = amp * sin(f * 3.14159);
            node += side * (hash13(vec3(roll, float(k), seed)) - 0.5) * 2.0 * sway
                  + lift * (hash13(vec3(roll, float(k) + 5.0, seed)) - 0.5) * 2.0 * sway;
        }
        sum += core * segment_glow(ro, rd, tmax, prev, node, radius);
        prev = node;
    }
    // Soft halo along the straight line under the crackle.
    sum += tint * segment_glow(ro, rd, tmax, a, b, radius * 5.0) * 0.45;
    return sum;
}

// Four corner brackets framing the sticky target, in the target's own place in
// the world rather than pinned to the middle of the screen. Red says the mark
// is hostile, green says it is an ally the heal will reach. The frame is turned
// to face the eye, so it reads the same from any approach instead of thinning
// to a line when the arena is crossed sideways. Its span stays the width of a
// body, which is what makes it look like a frame around something; only the
// stroke thickens with range, so a mark across the plaza is still a mark rather
// than a sub-pixel shimmer.
vec3 target_mark_glow(vec3 ro, vec3 rd, float tmax, vec3 centre, float relation) {
    if (relation < 0.5) return vec3(0.0);
    vec3 tint = (relation < 1.5) ? vec3(1.00, 0.26, 0.16) : vec3(0.38, 1.00, 0.36);

    vec3 to_mark = centre - ro;
    float dist = length(to_mark);
    if (dist < 0.6) return vec3(0.0);
    vec3 view = to_mark / dist;
    // Standing directly over a target makes world up useless as a reference,
    // so the frame rolls onto another axis rather than going to pieces.
    vec3 ref = abs(view.z) < 0.99 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    vec3 right = normalize(cross(view, ref));
    vec3 up = cross(right, view);

    const float span = 0.62;   // half-width of the frame, about a robe across
    const float arm  = 0.26;   // how far each corner runs before it stops
    float thick = max(0.030, dist * 0.0025);
    if (!ray_near(ro, rd, centre, centre, span * 1.4143 + thick * 2.6)) return vec3(0.0);

    vec3 sum = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        float sx = (i == 0 || i == 2) ? -1.0 : 1.0;
        float sy = (i < 2) ? 1.0 : -1.0;
        vec3 corner = centre + right * (sx * span) + up * (sy * span);
        sum += segment_glow(ro, rd, tmax, corner, corner - right * (sx * arm), thick);
        sum += segment_glow(ro, rd, tmax, corner, corner - up * (sy * arm), thick);
    }
    return tint * sum * 1.4;
}

// ---------------------------------------------------------------------------
// World geometry

// Walk through the union of walkable boxes. Returns the wall/floor hit, or
// false with mat = MAT_SKY when the ray escapes upward.
// Nearest entry into any walkable box for a ray that starts outside the world.
float world_entry(vec3 ro, vec3 rd) {
    float best = -1.0;
    for (int i = 0; i < NFLOOR; i++) {
        vec4 c = floor_boxes[2 * i];
        vec4 hh = floor_boxes[2 * i + 1];
        vec3 h = hh.xyz;
        vec3 lo = rot_z(ro - c.xyz, c.w, hh.w);
        vec3 ld = rot_z(rd, c.w, hh.w);
        ld += vec3(equal(ld, vec3(0.0))) * 1e-6;
        vec3 inv = 1.0 / ld;
        vec3 t0s = (-h - lo) * inv;
        vec3 t1s = (h - lo) * inv;
        vec3 tmn = min(t0s, t1s);
        vec3 tmx = max(t0s, t1s);
        float tn = max(max(tmn.x, tmn.y), tmn.z);
        float tf = min(min(tmx.x, tmx.y), tmx.z);
        if (tf < max(tn, 0.0) || tn <= 0.0) continue;
        if (best < 0.0 || tn < best) best = tn;
    }
    return best;
}

bool world_trace(vec3 ro, vec3 rd, out float t, out vec3 n, out int mat) {
    float tcur = 0.0;
    vec3 ncur = vec3(0.0, 0.0, 1.0);
    for (int step = 0; step < 8; step++) {
        if (step == 0) {
            // Camera outside the walkable volume (lobby orbit): jump to the first box.
            bool inside = false;
            for (int i = 0; i < NFLOOR; i++) {
                vec4 c = floor_boxes[2 * i];
                vec4 hh = floor_boxes[2 * i + 1];
                vec3 lp = rot_z(ro - c.xyz, c.w, hh.w);
                if (all(lessThanEqual(abs(lp), hh.xyz))) { inside = true; break; }
            }
            if (!inside) {
                float te = world_entry(ro, rd);
                if (te < 0.0) {
                    t = 1e5; n = vec3(0.0, 0.0, -1.0); mat = MAT_SKY;
                    return false;
                }
                tcur = te;
            }
        }
        vec3 p = ro + rd * (tcur + 0.01);
        float best_exit = -1.0;
        vec3 best_n = vec3(0.0, 0.0, 1.0);
        for (int i = 0; i < NFLOOR; i++) {
            vec4 c = floor_boxes[2 * i];
            vec4 hh = floor_boxes[2 * i + 1];
            vec3 h = hh.xyz;
            float s = c.w;
            float co = hh.w;
            vec3 lp = rot_z(p - c.xyz, s, co);
            if (any(greaterThan(abs(lp), h))) continue;
            vec3 ld = rot_z(rd, s, co);
            vec3 sd = sign(ld);
            sd += vec3(equal(sd, vec3(0.0)));
            vec3 ald = max(abs(ld), vec3(1e-6));
            vec3 tt = (h - lp * sd) / ald;
            float te = min(tt.x, min(tt.y, tt.z));
            if (te > best_exit) {
                best_exit = te;
                vec3 ln = (te == tt.x) ? vec3(-sd.x, 0.0, 0.0) : ((te == tt.y) ? vec3(0.0, -sd.y, 0.0) : vec3(0.0, 0.0, -sd.z));
                best_n = unrot_z(ln, s, co);
            }
        }
        if (best_exit < 0.0) {
            if (step == 0) {
                t = 1e5; n = vec3(0.0, 0.0, -1.0); mat = MAT_SKY;
                return false;
            }
            t = tcur; n = ncur;
            mat = ncur.z > 0.5 ? MAT_FLOOR : (ncur.z < -0.5 ? MAT_SKY : MAT_WALL);
            return mat != MAT_SKY;
        }
        tcur = tcur + 0.01 + best_exit;
        ncur = best_n;
    }
    t = tcur; n = ncur;
    mat = ncur.z > 0.5 ? MAT_FLOOR : (ncur.z < -0.5 ? MAT_SKY : MAT_WALL);
    return mat != MAT_SKY;
}

bool solid_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n) {
    bool hit = false;
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    for (int i = 0; i < NSOLID; i++) {
        vec4 c = solid_boxes[2 * i];
        vec4 hh = solid_boxes[2 * i + 1];
        vec3 h = hh.xyz;
        float s = c.w;
        float co = hh.w;
        vec3 lo = rot_z(ro - c.xyz, s, co);
        vec3 ld = rot_z(rd, s, co);
        ld += vec3(equal(ld, vec3(0.0))) * 1e-6;
        vec3 inv = 1.0 / ld;
        vec3 t0s = (-h - lo) * inv;
        vec3 t1s = (h - lo) * inv;
        vec3 tmn = min(t0s, t1s);
        vec3 tmx = max(t0s, t1s);
        float tn = max(max(tmn.x, tmn.y), tmn.z);
        float tf = min(min(tmx.x, tmx.y), tmx.z);
        if (tf < max(tn, 0.0) || tn <= 0.02 || tn >= t) continue;
        t = tn;
        hit = true;
        vec3 ln = (tn == tmn.x) ? vec3(-sign(ld.x), 0.0, 0.0) : ((tn == tmn.y) ? vec3(0.0, -sign(ld.y), 0.0) : vec3(0.0, 0.0, -sign(ld.z)));
        n = unrot_z(ln, s, co);
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Ore pylons
//
// A tower is a stack of ore bumps on a helix. Where the bumps are, how big
// each one is and how the stack settles when it is cut are all decided in
// src/tower_nodes.odin; the shader never sees a bump. It sees tower_grid: the
// welded, roughened rock baked to signed distance, which costs one texture
// read per step however many bumps are standing. Chip damage is a scar
// (pylon_wounds) on top of the shape the bake already ate into.

#include "ore_noise.glsl"

const float PYLON_GRAIN_FREQ = 2.10;             // TOWER_GRAIN_FREQ
const float TOWER_GRAIN_AMP = 0.12;              // TOWER_GRAIN_AMP
const vec3 PYLON_GRID = vec3(32.0, 32.0, 128.0); // TOWER_GRID_XY, TOWER_GRID_Z
const int PYLON_MARCH = 48;
const float PYLON_TMIN = 0.02;
// The bake's grain is steeper than a true distance, so a step takes less than
// the whole of what the field says is clear.
const float PYLON_RELAX = 0.75;
// Close enough to call the surface, per metre of ray: under a pixel at 1080p.
const float PYLON_HIT = 0.0010;

vec3 ore_tint(float ore) {
    if (ore < 1.5) return vec3(1.00, 0.44, 0.24);   // ember
    if (ore < 2.5) return vec3(0.34, 0.68, 1.00);   // tide
    if (ore < 3.5) return vec3(0.42, 0.95, 0.52);   // verdant
    return vec3(1.00, 0.82, 0.32);                  // gold
}

// The rock itself, before any vein light. Darker and warmer than the arena
// walls so a pylon does not camouflage as furniture. Gold is the prize.
vec3 ore_stone(float ore) {
    if (ore > 3.5) return vec3(0.28, 0.22, 0.11);
    if (ore < 1.5) return vec3(0.20, 0.12, 0.10);   // ember
    if (ore < 2.5) return vec3(0.10, 0.14, 0.20);   // tide
    return vec3(0.11, 0.18, 0.12);                  // verdant
}

float pylon_fbm2(vec3 p) {
    return pylon_vnoise(p) * 0.65 + pylon_vnoise(p * 2.13) * 0.35;
}

float pylon_grain(vec3 p, float radius, float seed) {
    vec3 q = p * (PYLON_GRAIN_FREQ / max(radius, 0.5)) + vec3(seed, seed * 0.3, -seed);
    return pylon_fbm2(q);
}

// Where the rock is rich. Drives the vein light on an intact face and the
// brighter seams on a cut one.
float pylon_ridged(vec3 p) {
    float n = pylon_vnoise(p);
    float r = 1.0 - abs(n * 2.0 - 1.0);
    return r * r;
}

float pylon_vein(vec3 p, float seed) {
    vec3 q = p * 0.9 + vec3(seed * 1.7, seed * 0.4, seed * 2.1);
    float v = pylon_ridged(q);
    v = max(v, pylon_ridged(p * 1.7 + vec3(seed, seed * 2.0, -seed)) * 0.55);
    return pow(clamp(v, 0.0, 1.0), 6.0);
}

// The ore a tower draws as and glows as. A lane tower is its owner's; the
// centre is gold until it is flattened and then whichever team is raising
// its own tower there.
float pylon_glow_ore(int i) {
    return pylon_shape[i].w;
}

// Bite scars in tower-local space. Collision stays on the bump; this only
// powders and lights the face you are mining.
float pylon_scar(int i, vec3 lp) {
    float s = 0.0;
    for (int k = 0; k < 4; k++) {
        vec4 w = pylon_wounds[i * 4 + k];
        if (w.w < 0.02) continue;
        float d = length(lp - w.xyz) / max(w.w, 0.02);
        s = max(s, 1.0 - smoothstep(0.45, 1.05, d));
    }
    return s;
}

// Tower i's baked rock at a point in its own frame.
vec4 pylon_sample(int i, vec3 lp, vec3 inv_size) {
    vec3 u = (lp - pylon_grid_min[i].xyz) * inv_size;
    // Slots sit side by side along x; stay half a voxel inside this one so the
    // filter never reaches the neighbour's rock.
    float edge = 0.5 / PYLON_GRID.x;
    u.x = (float(i) + clamp(u.x, edge, 1.0 - edge)) * (1.0 / float(NPYLON));
    return textureLod(tower_grid, u, 0.0);
}

// March tower i's slot along a ray given in the tower's frame.
// mat: x 1 bump .. 0 last-stand core, y damage 0..1.
bool pylon_trace_local(int i, vec3 ro, vec3 rd, float max_t, out float t, out vec3 n, out vec2 mat) {
    t = max_t;
    n = vec3(0.0, 0.0, 1.0);
    mat = vec2(1.0, 0.0);

    // The slot, less the half voxel at each face the filter cannot fill.
    vec3 size = pylon_grid_size[i].xyz;
    vec3 cell = size / PYLON_GRID;
    vec3 bmin = pylon_grid_min[i].xyz + 0.5 * cell;
    vec3 bmax = pylon_grid_min[i].xyz + size - 0.5 * cell;
    vec3 sd = mix(rd, vec3(1e-6), lessThan(abs(rd), vec3(1e-6)));
    vec3 ta = (bmin - ro) / sd;
    vec3 tb = (bmax - ro) / sd;
    vec3 tlo = min(ta, tb);
    vec3 thi = max(ta, tb);
    float t0 = max(max(tlo.x, tlo.y), max(tlo.z, PYLON_TMIN));
    float t1 = min(min(thi.x, thi.y), min(thi.z, max_t));
    if (t0 >= t1) return false;

    vec3 inv_size = 1.0 / size;
    float tcur = t0;
    float prev_t = t0;
    float prev_d = 0.0;
    float d = 0.0;
    bool hit = false;
    for (int s = 0; s < PYLON_MARCH; s++) {
        d = pylon_sample(i, ro + rd * tcur, inv_size).r;
        float eps = PYLON_HIT * max(tcur, 1.0);
        if (d < eps) {
            hit = true;
            break;
        }
        prev_t = tcur;
        prev_d = d;
        tcur += max(d * PYLON_RELAX, eps);
        if (tcur > t1) return false;
    }
    // Out of steps along a face it has been skimming: closer to rock than to
    // open air, so it is rock. Saying "miss" here is what punches holes.
    if (!hit && d > 0.03) return false;
    // Overshot into the rock: back up along the last step to the crossing.
    if (d < 0.0 && prev_d > 0.0) {
        tcur = mix(prev_t, tcur, prev_d / (prev_d - d));
    }

    vec3 p = ro + rd * tcur;
    float e = 0.75 * min(cell.x, cell.z);
    vec2 k = vec2(e, -e);
    vec4 s0 = pylon_sample(i, p + k.xyy, inv_size);
    vec4 s1 = pylon_sample(i, p + k.yyx, inv_size);
    vec4 s2 = pylon_sample(i, p + k.yxy, inv_size);
    vec4 s3 = pylon_sample(i, p + k.xxx, inv_size);
    vec3 g = k.xyy * s0.r + k.yyx * s1.r + k.yxy * s2.r + k.xxx * s3.r;
    n = g * inversesqrt(max(dot(g, g), 1e-12));
    mat = 0.25 * (s0.gb + s1.gb + s2.gb + s3.gb);
    t = tcur;
    return true;
}

// Nearest pylon along the ray. `local` and `mat` come back so the material
// stage can tell core from bump, and whole rock from chewed, without redoing
// the transform.
bool pylon_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx, out vec3 local, out vec2 mat) {
    bool hit = false;
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = 0;
    local = vec3(0.0);
    mat = vec2(1.0, 0.0);
    for (uint m = marked(objects_here, TILE_PYLONS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        if (pylon_bound[i].x < 0.5) continue;
        float yaw = pylons[i].w;
        float s = sin(yaw);
        float c = cos(yaw);
        vec3 lo = rot_z(ro - pylons[i].xyz, s, c);
        vec3 ld = rot_z(rd, s, c);
        float lt;
        vec3 ln;
        vec2 lm;
        if (!pylon_trace_local(i, lo, ld, t, lt, ln, lm)) continue;
        t = lt;
        n = unrot_z(ln, s, c);
        idx = i;
        local = lo + ld * lt;
        mat = lm;
        hit = true;
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Rocks
//
// Loose ore, tumbling. Twelve flat faces, traced as six slabs: each axis has a
// face out one way and another out the other, and the ray is inside the rock
// where it is inside all six. Which rocks a pixel has to try comes from
// rock_tiles, filled on the CPU as they are packed (src/client/render_rocks.odin).

// Twin of ROCK_AXIS in src/ore_chunks.odin.
const vec3 ROCK_AXIS[6] = vec3[6](
    vec3(0.0, 0.5257311, 0.8506508),
    vec3(0.0, -0.5257311, 0.8506508),
    vec3(0.5257311, 0.8506508, 0.0),
    vec3(-0.5257311, 0.8506508, 0.0),
    vec3(0.8506508, 0.0, 0.5257311),
    vec3(0.8506508, 0.0, -0.5257311)
);

vec3 quat_rot(vec4 q, vec3 v) {
    vec3 t = 2.0 * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
}
vec3 quat_unrot(vec4 q, vec3 v) {
    return quat_rot(vec4(-q.xyz, q.w), v);
}

bool rock_hit(int i, vec3 ro, vec3 rd, float tmax, out float t, out vec3 n) {
    vec4 rk = rocks[i];
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    vec3 oc = ro - rk.xyz;
    float b = dot(oc, rd);
    if (dot(oc, oc) - b * b > rk.w * rk.w) return false;
    // Start from the near side of the sphere: from across the arena the slabs
    // would otherwise be a small difference of large numbers.
    float skip = max(-b - rk.w, 0.0);
    vec3 lo = quat_unrot(rock_rot[i], oc + rd * skip) / rk.w;
    vec3 ld = quat_unrot(rock_rot[i], rd) / rk.w;
    int base = int(rock_fx[i].y + 0.5) * 6;
    float tn = -1e6;
    float tf = 1e6;
    vec3 ln = vec3(0.0, 0.0, 1.0);
    for (int a = 0; a < 6; a++) {
        vec2 cut = rock_slabs[base + a].xy;
        float o = dot(lo, ROCK_AXIS[a]);
        float d = dot(ld, ROCK_AXIS[a]);
        if (abs(d) < 1e-6) d = 1e-6;
        float ta = (cut.x - o) / d;
        float tb = (-cut.y - o) / d;
        float enter = min(ta, tb);
        if (enter > tn) { tn = enter; ln = ROCK_AXIS[a] * -sign(d); }
        tf = min(tf, max(ta, tb));
    }
    if (tn > tf || tn + skip < 0.02 || tn + skip >= tmax) return false;
    t = tn + skip;
    n = quat_rot(rock_rot[i], ln);
    return true;
}

bool rock_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx) {
    bool hit = false;
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = 0;
    for (int w = 0; w < 4; w++) {
        uint bits = rocks_here[w];
        for (int k = 0; k < 32; k++) {
            if (bits == 0u) break;
            int i = w * 32 + findLSB(int(bits));
            bits &= bits - 1u;
            float rt;
            vec3 rn;
            if (rock_hit(i, ro, rd, t, rt, rn)) {
                t = rt; n = rn; idx = i; hit = true;
            }
        }
    }
    return hit;
}

// How close a point on a rock (in its own unit frame) is to the edge between
// two faces: the second smallest distance to any of the twelve planes.
float rock_edge(int i, vec3 lp) {
    int base = int(rock_fx[i].y + 0.5) * 6;
    float a0 = 1e3;
    float a1 = 1e3;
    for (int a = 0; a < 6; a++) {
        vec2 cut = rock_slabs[base + a].xy;
        float o = dot(lp, ROCK_AXIS[a]);
        float d = min(cut.x - o, cut.y + o);
        if (d < a0) { a1 = a0; a0 = d; } else { a1 = min(a1, d); }
    }
    return a1;
}

// ---------------------------------------------------------------------------
// Crushers
//
// A square iron case with a hopper sunk in the top and two toothed rolls under
// it. The front is open twice over: a grille for the hopper's front plate, at a
// standing player's eye, and a window onto the ends of the rolls. Marched, because
// the rolls are not a shape with an answer, but only by rays that enter its
// box. Dimensions are CRUSHER_* in src/crusher.odin; local x points out of the
// front.

const float CR_HALF = 1.45;
const float CR_RIM_Z = 2.00;
const float CR_THROAT_Z = 1.25;
const float CR_THROAT = 0.55;
const float CR_ROLL_Z = 0.95;
const float CR_ROLL_Y = 0.52;
const float CR_CHEEK = 0.6;
const vec2 CR_RAMP = vec2(1.8, 2.6);
const vec2 CR_WIN = vec2(0.98, 0.38);
const int CR_MARCH = 56;

const float CR_CASE = 0.0;
const float CR_ROLL = 1.0;
const float CR_PLATE = 2.0;

float sd_box(vec3 p, vec3 h) {
    vec3 q = abs(p) - h;
    return length(max(q, vec3(0.0))) + min(max(q.x, max(q.y, q.z)), 0.0);
}

// x distance, y which part.
vec2 crusher_sdf(vec3 p, float turn) {
    float m = max(abs(p.x), abs(p.y));
    // The case, less the hopper, less the space the rolls turn in, less the
    // window in front of them.
    float body = sd_box(p - vec3(0.0, 0.0, 0.5 * CR_RIM_Z), vec3(CR_HALF, CR_HALF, 0.5 * CR_RIM_Z) - 0.03) - 0.03;
    float wide = mix(CR_THROAT, CR_HALF - 0.12, clamp((p.z - CR_THROAT_Z) / (CR_RIM_Z - CR_THROAT_Z), 0.0, 1.4));
    float hopper = max((m - wide) * 0.66, CR_THROAT_Z - p.z);
    float well = sd_box(p - vec3(0.0, 0.0, 0.80), vec3(0.80, 0.98, 0.52));
    float window = sd_box(p - vec3(1.3, 0.0, 0.80), vec3(0.6, CR_WIN.x, CR_WIN.y));
    // Everything in front of the hopper goes but the bars the rocks lie on.
    float bars = max((m - wide) * 0.66 - 0.05, abs(fract(p.y * 3.0) - 0.5) / 3.0 - 0.022);
    float grille = max(sd_box(p - vec3(1.0, 0.0, 1.55), vec3(0.75, 1.15, 0.25)), -bars);
    body = max(body, -min(min(hopper, grille), min(well, window)));
    // Sides standing up past the rim, sloped down to the front.
    float cheek_top = CR_RIM_Z + CR_CHEEK * clamp(0.75 - p.x * 0.35, 0.3, 1.0);
    float cheek = max(sd_box(vec3(p.x, abs(p.y) - (CR_HALF - 0.07), p.z - 2.1), vec3(CR_HALF, 0.07, 0.6)), (p.z - cheek_top) * 0.9);
    // Corner posts.
    float post = sd_box(vec3(abs(p.x) - CR_HALF + 0.03, abs(p.y) - CR_HALF + 0.03, p.z - 1.04), vec3(0.10, 0.10, 1.04)) - 0.015;
    vec2 best = vec2(min(min(body, cheek), post), CR_CASE);
    // The ramp up into the corner behind.
    vec2 u = normalize(vec2(-CR_RAMP.x, CR_RAMP.y));
    vec2 q = p.xz - vec2(-CR_HALF + 0.05, CR_RIM_Z);
    float len = 0.5 * length(CR_RAMP);
    float ramp = sd_box(vec3(dot(q, u) - len, p.y, dot(q, vec2(u.y, -u.x)) + 0.07), vec3(len, 2.3, 0.07));
    if (ramp < best.x) best = vec2(ramp, CR_PLATE);
    // Rolls, teeth and all. They turn in at the top, so the two run opposite ways.
    float side = p.y < 0.0 ? -1.0 : 1.0;
    vec2 rp = vec2(p.y - side * CR_ROLL_Y, p.z - CR_ROLL_Z);
    float ang = atan(rp.y, rp.x) - side * turn;
    float tooth = smoothstep(-0.2, 0.7, cos(ang * 7.0 + p.x * 4.0));
    float roll = max((length(rp) - (0.31 + 0.10 * tooth)) * 0.62, abs(p.x) - 0.78);
    if (roll < best.x) best = vec2(roll, CR_ROLL);
    return best;
}

// Finds the one machine the ray enters, then marches it. crusher_sdf is called
// from one place on purpose. Every call is a whole copy of it in the compiled
// shader, and size alone costs: before the screen tiles, a second copy here
// tipped Intel's driver into running half as many pixels at once and the whole
// frame took nearly twice as long, crusher in sight or not. With the tiles it
// always runs that way, for less than half the time all the same.
bool crusher_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx, out float part, out vec3 local) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = -1;
    part = 0.0;
    local = vec3(0.0);
    float t0 = tmax;
    float t1 = tmax;
    vec3 lo = vec3(0.0);
    vec3 ld = vec3(0.0, 0.0, 1.0);
    vec2 sc = vec2(0.0, 1.0);
    // They stand 200 m apart, one to a base with walls between, so the nearest
    // one entered is the only one that matters.
    for (uint m = marked(objects_here, TILE_CRUSHERS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        if (!bounds_hit(ro, rd, crushers[i].xyz + vec3(0.0, 0.0, 2.3), 4.9, t0)) continue;
        vec2 s = vec2(sin(crushers[i].w), cos(crushers[i].w));
        vec3 o = rot_z(ro - crushers[i].xyz, s.x, s.y);
        vec3 d = rot_z(rd, s.x, s.y);
        d = mix(d, vec3(1e-6), lessThan(abs(d), vec3(1e-6)));
        vec3 ta = (vec3(-CR_HALF - CR_RAMP.x, -2.35, 0.0) - o) / d;
        vec3 tb = (vec3(CR_HALF + 0.1, 2.35, CR_RIM_Z + CR_RAMP.y + 0.1) - o) / d;
        vec3 tl = min(ta, tb);
        vec3 th = max(ta, tb);
        float enter = max(max(tl.x, tl.y), max(tl.z, 0.02));
        float leave = min(min(th.x, th.y), min(th.z, tmax));
        if (enter >= leave || enter >= t0) continue;
        t0 = enter; t1 = leave; lo = o; ld = d; sc = s; idx = i;
    }
    if (idx < 0) { idx = 0; return false; }

    float turn = crusher_fx[idx].y;
    float tc = t0;
    // The march, and then four more samples round the point it stopped at (the
    // corners of a tetrahedron) for the normal.
    int tap = -1;
    float e = 0.0;
    vec3 c = vec3(0.0);
    vec3 g = vec3(0.0);
    for (int k = 0; k < CR_MARCH + 4; k++) {
        vec2 d = crusher_sdf(lo + ld * tc + c * e, turn);
        if (tap < 0) {
            if (d.x >= 0.0012 * max(tc, 1.0)) {
                tc += d.x;
                if (tc >= t1 || k >= CR_MARCH) return false;
                continue;
            }
            part = d.y;
            e = 0.004 * max(1.0, tc * 0.1);
        } else {
            g += c * d.x;
        }
        tap++;
        if (tap > 3) break;
        vec2 s = vec2((tap & 2) != 0 ? 1.0 : -1.0, (tap & 1) != 0 ? 1.0 : -1.0);
        c = vec3(s.x * s.y, s);
    }
    if (tap < 4) return false;
    local = lo + ld * tc;
    g *= inversesqrt(max(dot(g, g), 1e-16));
    t = tc;
    n = unrot_z(g, sc.x, sc.y);
    return true;
}

// Where the rock is being bitten.
vec3 crusher_nip(int i) {
    return crushers[i].xyz + vec3(0.0, 0.0, CR_ROLL_Z + 0.25);
}

// ---------------------------------------------------------------------------
// Vacuums: air winding into the mouth. Bands of it run down a cone and turn as
// they come, taken at a few points along the ray where it crosses the cone.
vec3 vacuum_glow(vec3 ro, vec3 rd, float tmax) {
    vec3 sum = vec3(0.0);
    const float REACH = 4.6;
    for (uint m = marked(objects_here, TILE_VACS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        float strength = vacs[i].w;
        if (strength < 0.01) continue;
        vec3 at = vacs[i].xyz;
        vec3 dir = vac_dir[i].xyz;
        if (!ray_near(ro, rd, at, at + dir * REACH, 2.2)) continue;
        vec3 side = normalize(cross(dir, abs(dir.z) > 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0)));
        vec3 up = cross(side, dir);
        float mid = dot(at + dir * (REACH * 0.5) - ro, rd);
        float t0 = max(mid - REACH * 0.62, 0.05);
        float t1 = min(mid + REACH * 0.62, tmax);
        if (t1 <= t0) continue;
        float acc = 0.0;
        for (int k = 0; k < 7; k++) {
            vec3 p = ro + rd * mix(t0, t1, (float(k) + 0.5) / 7.0) - at;
            float s = dot(p, dir);
            if (s < 0.0 || s > REACH) continue;
            vec2 q = vec2(dot(p, side), dot(p, up));
            float wide = 0.08 + s * 0.42;
            float r = length(q) / wide;
            if (r > 1.0) continue;
            float ang = atan(q.y, q.x + 1e-6);
            float band = smoothstep(0.35, 1.0, sin(ang * 3.0 + s * 4.5 + WORLD_T * 15.0));
            acc += band * r * (1.0 - r) * 4.0 * (1.0 - s / REACH);
        }
        sum += mix(vec3(0.85, 0.92, 1.0), team_tint(vac_dir[i].w), 0.45) * acc * strength * 0.20;
    }
    return sum;
}

// ---------------------------------------------------------------------------
// Wisps (players)

// A wisp is a hooded robe with nothing inside it but light (robe_trace) and
// three motes orbiting it. Positions arrive pre-animated (bob applied on the
// CPU once per frame); `c` is the centre of the 1.72 m character.
vec3 wisp_center(vec4 w, float phase) {
    return w.xyz;
}

// Where the light comes from: the face inside the hood.
vec3 wisp_glow_center(vec4 w) {
    return w.xyz + vec3(0.0, 0.0, 0.52 * (0.82 + 0.18 * fract(w.w)));
}

// Death: a wisp that is killed swells where it fell, as though the light inside
// were filling the cloth, and then bursts into a flash the colour of its team.
// robe_fx[i].y is the seconds since it died (0 while it lives), timed on the CPU
// so every client sees the same swell and the same burst.
const float DEATH_SWELL_SEC = 0.40;   // how long the robe fills before it goes
const float DEATH_POP_SEC   = 0.12;   // how long the flash it bursts into lasts
const float DEATH_SWELL     = 1.8;    // how much bigger the robe is when it bursts
const float DEATH_GLOW      = 1.5;    // how much harder the light inside shines by then
const float DEATH_FLARE     = 4.0;    // how much harder the burst lights the stone than a living wisp

// How far the wisp has filled: 1 while it lives, easing out to DEATH_SWELL, so
// the swell is quick at first and slows as the cloth runs out.
float death_swell(float death_t) {
    if (death_t <= 0.0) return 1.0;
    float f = min(death_t / DEATH_SWELL_SEC, 1.0);
    return 1.0 + f * f * (DEATH_SWELL - 1.0);
}

// How much brighter the light inside is: 0 while the wisp lives, up to
// DEATH_GLOW just before it bursts.
float death_glow(float death_t) {
    if (death_t <= 0.0) return 0.0;
    float f = min(death_t / DEATH_SWELL_SEC, 1.0);
    return f * f * DEATH_GLOW;
}

// 0 -> 1 across the flash; below 0 while the robe is still filling, above 1 once
// the wisp is gone.
float death_pop_frac(float death_t) {
    return (death_t - DEATH_SWELL_SEC) / DEATH_POP_SEC;
}

// The body itself is gone from the moment it bursts.
bool death_burst(float death_t) {
    return death_t > DEATH_SWELL_SEC;
}

// How hard a wisp lights what is around it through its death: brighter as it
// fills, a flare as it bursts, and then out.
float death_light(float death_t) {
    float pop = death_pop_frac(death_t);
    if (pop <= 0.0) return 1.0 + death_glow(death_t);
    return DEATH_FLARE * max(1.0 - pop, 0.0);
}

// The motes only; the cloth and the face are the robe's. `swell` carries them out
// with the robe as it fills, so they are never swallowed by it.
bool wisp_hit_parts(vec3 ro, vec3 rd, vec3 c, float life, float swell, float tmin, float tmax, out float t, out vec3 n, out float part) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    part = 2.0;
    float scale = (0.82 + 0.18 * life) * swell;
    if (!bounds_hit(ro, rd, c, 0.55 * scale, tmax)) return false;

    bool hit = false;
    float best = tmax;
    float et;
    vec3 en;
    float a1 = WORLD_T * 2.55 + c.x * 3.1;
    float a2 = WORLD_T * 1.85 + c.y * 2.4;
    float a3 = WORLD_T * 3.15 + c.z * 1.7;
    vec3 m1 = c + vec3(cos(a1), sin(a1), 0.28 * sin(a1 * 1.35)) * (0.42 * scale);
    vec3 m2 = c + vec3(cos(a2 + 2.094), sin(a2 + 2.094), 0.22 * cos(a2 * 1.2)) * (0.36 * scale);
    vec3 m3 = c + vec3(cos(a3 + 4.188), sin(a3 + 4.188), 0.16 * sin(a3 * 0.9)) * (0.30 * scale);
    if (intersect_sphere(ro, rd, m1, 0.070 * scale, tmin, best, et, en)) { best = et; n = en; part = 2.0; hit = true; }
    if (intersect_sphere(ro, rd, m2, 0.055 * scale, tmin, best, et, en)) { best = et; n = en; part = 2.0; hit = true; }
    if (intersect_sphere(ro, rd, m3, 0.042 * scale, tmin, best, et, en)) { best = et; n = en; part = 2.0; hit = true; }
    t = best;
    return hit;
}

bool wisp_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out float team, out float hp, out float part) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    team = 0.0;
    hp = 1.0;
    part = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_WISPS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 w = wisps[i];
        if (w.w < 0.5) continue;
        float death_t = robe_fx[i].y;
        // The motes go with the body when it bursts
        if (death_burst(death_t)) continue;
        float wteam = floor(w.w);
        float whp = fract(w.w);
        vec3 c = wisp_center(w, float(i) * 2.21);
        float wt, wp;
        vec3 wn;
        if (wisp_hit_parts(ro, rd, c, whp, death_swell(death_t), 0.04, t, wt, wn, wp)) {
            t = wt; n = wn; part = wp; team = wteam; hp = whp; hit = true;
        }
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Lane minions: a team's ore, walking.
//
// Deliberately not built like a wisp. A wisp is light wearing cloth; these are
// rock that stood up, so they are made of the same ore_stone and lit by the
// same seams as the pylon the ore came out of. Three sizes of one body, because
// what a lane has to read at a glance is only ever: whose is it, which of the
// three is it, and how close is it to coming apart.

// radius, height, head radius
vec3 minion_dims(float kind) {
    if (kind > 2.5) return vec3(0.52, 1.78, 0.34);  // heavy  (Minion_Kind.Heavy  = 3)
    if (kind > 1.5) return vec3(0.34, 1.14, 0.24);  // pusher (Minion_Kind.Pusher = 2)
    return vec3(0.32, 1.02, 0.23);                  // fodder (Minion_Kind.Fodder = 1)
}

bool minion_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx, out float part) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = 0;
    part = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_MINIONS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 mn = minions[i];
        if (mn.w < 0.5) continue;
        vec3 dim = minion_dims(minion_fx[i].z);
        vec3 c = mn.xyz + vec3(0.0, 0.0, dim.y * 0.5);
        if (!bounds_hit(ro, rd, c, dim.y * 0.8, t)) continue;

        // A trudge, rocked through the whole body: it has no limbs to animate,
        // and a lump of rock swinging arms would be a different creature.
        float rate = (minion_fx[i].z > 2.5) ? 3.0 : 4.6;
        float gait = WORLD_T * rate + minion_fx[i].w * 6.283;
        vec3 torso = c + vec3(0.0, 0.0, 0.04 * dim.y * sin(gait * 2.0));

        float s = sin(minion_fx[i].x), cs = cos(minion_fx[i].x);
        vec3 fwd = vec3(cs, s, 0.0);
        vec3 side = vec3(-s, cs, 0.0);

        float et;
        vec3 en;
        if (intersect_ellipsoid(ro, rd, torso, vec3(dim.x, dim.x * 0.84, dim.y * 0.40), 0.04, t, et, en)) {
            t = et; n = en; idx = i; part = 0.0; hit = true;
        }
        // Head, leaned into the walk. Whichever way it is looking is the way it
        // is about to go, which is the only tell a fodder gives before it rushes.
        vec3 head = torso + vec3(0.0, 0.0, dim.y * 0.46) + fwd * (dim.x * 0.30 + 0.05 * dim.y * sin(gait));
        if (intersect_sphere(ro, rd, head, dim.z, 0.04, t, et, en)) {
            t = et; n = en; idx = i; part = 1.0; hit = true;
        }
        // Two shoulder lumps, so the silhouette is a hunched thing rather than
        // a pill.
        vec3 sh = torso + vec3(0.0, 0.0, dim.y * 0.22);
        if (intersect_sphere(ro, rd, sh + side * (dim.x * 0.88), dim.x * 0.62, 0.04, t, et, en)) {
            t = et; n = en; idx = i; part = 0.0; hit = true;
        }
        if (intersect_sphere(ro, rd, sh - side * (dim.x * 0.88), dim.x * 0.62, 0.04, t, et, en)) {
            t = et; n = en; idx = i; part = 0.0; hit = true;
        }
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Robes: every wisp is a hooded robe with nothing inside it but light.
//
// The body is two stacked open frusta, shoulder -> waist -> hem, so the profile
// bells out rather than tilting like a lampshade. The waist and hem ring
// centres come from a cloth simulated on the CPU (robe_simulate;
// robe_waists[i].xyz, robes[i].xyz): motion reaches the waist first and the hem
// later, so the cloth bends and flows rather than tilting whole. The wall
// slopes are blended across the waist so the bend shades smoothly.
//
// The hood is an ellipsoid leaned back so its peak droops behind, draped over
// the shoulder ring, with an opening cut toward the front. Through it is the
// dark lining and, floating in the dark, the face: two eyes and a smile drawn
// as light on a disc, the only thing in there.
//
// The cross-section is an ellipse, narrower front-to-back like cloth on a body:
// the frusta are traced in a space stretched along the wearer's facing. The
// cloth is pleated into ridges that displace the surface, so the silhouette
// scallops; they are pinned to the body's yaw at the shoulder and to a lagging
// yaw at the hem, so a turn twists them, and ripples travel down them so the
// cloth is never still. The analytic frustum hit is bent onto the pleats with
// two Newton steps. The hem edge is cut by a travelling wave so it flutters.
// Two quadratics and a handful of refinements per wisp: no marching.
//
// Weave, stitches, the lapel and the hood's gathers are shading on the hit.
// They drop out with distance, and a ray that misses the robe never evaluates them.

const float ROBE_SHOULDER_Z = 0.45;   // shoulder ring above the wisp centre, x scale
const float ROBE_R_SHOULDER = 0.24;   // side-to-side radii; front-to-back is x ROBE_DEPTH
const float ROBE_R_WAIST    = 0.37;
const float ROBE_R_HEM      = 0.55;
const float ROBE_DEPTH      = 0.82;
const float ROBE_WAIST_F    = 0.44;   // the waist ring's share of the drop (0.55 of 1.25 m)
const float ROBE_PLEATS     = 7.0;
const float ROBE_TMIN       = 0.04;

const vec3  HOOD_CENTER     = vec3(-0.03, 0.0, 0.58);   // body frame, x scale
const vec3  HOOD_RADII      = vec3(0.27, 0.30, 0.38);   // deep, wide, tall, in the leaned frame
const float HOOD_LEAN       = 0.38;                     // radians the peak leans back
const vec3  HOOD_OPEN_AXIS  = normalize(vec3(1.0, 0.0, -0.30));  // body frame: forward, a little down
const float HOOD_OPEN_COS   = 0.62;                     // half-angle ~52 degrees
const vec3  FACE_CENTER     = vec3(0.04, 0.0, 0.50);    // body frame, x scale; the disc faces forward

const float ROBE_PART_CLOTH = 0.0;
const float ROBE_PART_HOOD  = 1.0;
const float ROBE_PART_FACE  = 2.0;

// Into the space where the robe's cross-section is circular: stretched along
// the wearer's facing by 1 / ROBE_DEPTH about the wisp centre.
vec3 robe_space(vec3 p, vec3 c, vec3 fwd) {
    return p + fwd * (dot(p - c, fwd) * (1.0 / ROBE_DEPTH - 1.0));
}

// Body frame: x forward, y left, z up. Rotation only, so lengths are kept.
vec3 to_body(vec3 v, vec3 fwd) {
    return vec3(dot(v, fwd), dot(v, vec3(-fwd.y, fwd.x, 0.0)), v.z);
}
vec3 from_body(vec3 v, vec3 fwd) {
    return fwd * v.x + vec3(-fwd.y, fwd.x, 0.0) * v.y + vec3(0.0, 0.0, v.z);
}

// Hood frame: the body frame leaned back about the sideways axis, so the
// hood's tall axis runs up and behind.
vec3 to_hood(vec3 v) {
    float c = cos(HOOD_LEAN), s = sin(HOOD_LEAN);
    return vec3(c * v.x + s * v.z, v.y, -s * v.x + c * v.z);
}
vec3 from_hood(vec3 v) {
    float c = cos(HOOD_LEAN), s = sin(HOOD_LEAN);
    return vec3(c * v.x - s * v.z, v.y, s * v.x + c * v.z);
}

// Both roots of a ray against an axis-aligned ellipsoid at the origin, near
// then far. A miss reports both as -1. NaN-free (see intersect_sphere).
vec2 ellipsoid_roots(vec3 o, vec3 d, vec3 rad) {
    vec3 oo = o / rad;
    vec3 dd = d / rad;
    float a = dot(dd, dd);
    float b = dot(oo, dd);
    float cc = dot(oo, oo) - 1.0;
    float h = b * b - a * cc;
    float s = sqrt(max(h, 0.0));
    float ia = 1.0 / max(a, 1e-8);
    return (h < 0.0) ? vec2(-1.0) : vec2((-b - s) * ia, (-b + s) * ia);
}

// The face as light on a forward-facing disc: two eyes and a smile, 0..1.
// uv is sideways, up from the face centre, in metres at full size.
float robe_face(vec2 uv) {
    // Happy eyes: crescents tilted up at the outer corners. A lid scoops the
    // top, and a point in each burns hotter, so they read as gathered light.
    vec2 e = vec2(abs(uv.x) - 0.075, uv.y - 0.036 - abs(uv.x) * 0.28);
    float outer = 1.0 - smoothstep(0.78, 1.0, length(e / vec2(0.050, 0.032)));
    float lid = smoothstep(0.02, 0.62, length((e - vec2(0.0, 0.016)) / vec2(0.044, 0.026)));
    float eye = outer * (0.30 + 0.70 * lid);
    float glint = (1.0 - smoothstep(0.15, 1.0, length((e - vec2(0.012, 0.004)) / vec2(0.012, 0.009)))) * outer;
    // Smile: an arc below, thickest in the middle and thinning at the corners
    vec2 m = uv - vec2(0.0, 0.016);
    float r = length(m);
    float below = smoothstep(0.26, 0.60, -m.y / max(r, 1e-4));
    float taper = smoothstep(0.155, 0.035, abs(m.x));
    float width = 0.010 + 0.014 * taper;
    float arc = 1.0 - smoothstep(width * 0.45, width, abs(r - 0.102));
    return max(eye + glint * 0.85, arc * below);
}

// How much of the close-up cloth may show. Near: weave and stitches. Far: flat
// dye and a solid hem, so the threads never sparkle and the team's colour still
// reads across a lane. Distance, rather than pixel derivatives — a ray's
// material is not the same in every pixel of a quad.
float robe_detail(vec3 p) {
    return smoothstep(15.0, 5.5, length(p - cam_data.xyz));
}

// Weave brightness around 1. `u` and `v` are the thread phases. Shade-time only.
float robe_weave(float u, float v, float detail) {
    return 1.0 + 0.16 * sin(u) * sin(v) * detail;
}

// Beads of a stitched trim, 0..1. Callers fade them out with distance; the solid
// band under them is what still reads from across a lane.
float robe_stitches(float u) {
    return smoothstep(0.15, 0.82, 0.5 + 0.5 * sin(u));
}

// Pleat depth as a fraction of radius: shallow at the shoulder where the cloth
// is pulled tight, deeper toward the hem where it hangs loose, and swelling in
// ripples that run down the cloth, faster when the wearer moves.
float robe_pleat_amp(float f, float flutter) {
    float ripple = 0.75 + 0.25 * sin(f * 7.0 - WORLD_T * (2.2 + 4.0 * flutter));
    return (0.012 + 0.045 * f) * ripple;
}

// Angle around the wearer and the pleat phase there: the pleats follow the
// body's yaw at the shoulder and the hem's lagging yaw at the bottom.
float robe_pleat_phase(vec3 p, vec3 c, float f, float yaw, float hem_yaw) {
    float around = atan(p.y - c.y, p.x - c.x);
    return (around - mix(yaw, hem_yaw, f)) * ROBE_PLEATS;
}

// Both roots of a ray against the open frustum from centre pa (radius ra) to
// centre pb (radius rb): t along the ray, y the axial fraction (0 at pa, 1 at
// pb; outside [0, 1] is off the finite surface). Roots are ordered near, far.
// NaN-free on all paths (see intersect_sphere): a miss reports y = -1.
void frustum_roots(vec3 ro, vec3 rd, vec3 pa, vec3 pb, float ra, float rb, out vec2 t, out vec2 y) {
    vec3 ba = pb - pa;
    vec3 oa = ro - pa;
    float m0 = dot(ba, ba);
    float m1 = dot(oa, ba);
    float m2 = dot(rd, ba);
    float m3 = dot(rd, oa);
    float m5 = dot(oa, oa);
    float rr = ra - rb;
    float hy = m0 + rr * rr;
    float k2 = m0 * m0 - m2 * m2 * hy;
    float k1 = m0 * m0 * m3 - m1 * m2 * hy + m0 * ra * rr * m2;
    float k0 = m0 * m0 * m5 - m1 * m1 * hy + m0 * ra * (rr * m1 * 2.0 - m0 * ra);
    float h = k1 * k1 - k2 * k0;
    float s = sqrt(max(h, 0.0));
    // A ray running along a generatrix makes the quadratic linear; nudge it
    // rather than divide by zero. Sign-preserving so the roots keep their order.
    if (abs(k2) < 1e-7) k2 = (k2 < 0.0) ? -1e-7 : 1e-7;
    float ik2 = 1.0 / k2;
    float t0 = (-k1 - s) * ik2;
    float t1 = (-k1 + s) * ik2;
    t = vec2(min(t0, t1), max(t0, t1));
    y = (h < 0.0) ? vec2(-1.0) : (m1 + t * m2) / max(m0, 1e-6);
}

// Outward normal of a frustum wall at p: the radial direction tipped along the
// axis by `slope`, the wall's change of radius per unit length. Passing a slope
// blended between neighbouring frusta shades their junction as one bend.
vec3 frustum_normal(vec3 p, vec3 pa, vec3 pb, float slope) {
    vec3 ba = pb - pa;
    vec3 axis = ba * inversesqrt(max(dot(ba, ba), 1e-8));
    vec3 q = p - pa;
    vec3 radial = q - axis * dot(q, axis);
    radial *= inversesqrt(max(dot(radial, radial), 1e-8));
    return normalize(radial - axis * slope);
}

float frustum_slope(vec3 pa, vec3 pb, float ra, float rb) {
    return (rb - ra) * inversesqrt(max(dot(pb - pa, pb - pa), 1e-8));
}

// How far up from the hem the flutter wave has cut the cloth at this angle
// around the hem, as a fraction of the lower frustum's drop. The wave is
// anchored to the cloth's own yaw and runs faster and deeper the faster the
// wearer moves.
float robe_hem_cut(float around, float hem_yaw, float flutter) {
    float phase = around * 3.0 - hem_yaw;
    float wave = 0.5 + 0.5 * sin(phase + WORLD_T * (2.5 + 7.0 * flutter));
    wave += 0.35 * sin(around * 5.0 + hem_yaw * 2.0 - WORLD_T * (3.7 + 5.0 * flutter));
    return 1.0 - (0.04 + 0.16 * flutter) * clamp(wave, 0.0, 1.0);
}

// Signed distance of p from the pleated cloth of one segment, measured radially
// (positive outside). Also reports where along the segment p sits.
float robe_cloth(vec3 p, vec3 pa, vec3 ba, float m0, float ra, float rb, float f0, float f1,
                 vec3 c, float yaw, float hem_yaw, float flutter) {
    vec3 q = p - pa;
    float yk = dot(q, ba) / m0;
    vec3 radial = q - ba * yk;
    float f = mix(f0, f1, yk);
    float r = mix(ra, rb, yk) * (1.0 + robe_pleat_amp(f, flutter) * sin(robe_pleat_phase(p, c, f, yaw, hem_yaw)));
    return length(radial) - r;
}

// Nearest hit on one open frustum of the robe, bent onto the pleats. Works in
// robe space (see robe_space); `t` is in that space's ray parameter. f0..f1 is
// the span of the shoulder-to-hem fraction this segment covers, slope_a/b the
// wall slopes to shade with at each end. The hem segment is cut by the flutter
// wave, and `f` is stretched so 1 lands on the cut edge.
bool robe_segment(vec3 ro, vec3 rd, vec3 pa, vec3 pb, float ra, float rb, float f0, float f1,
                  float slope_a, float slope_b, vec3 c, float yaw, float hem_yaw, float flutter,
                  bool is_hem, inout float t, inout vec3 n, inout float f) {
    vec3 ba = pb - pa;
    float m0 = max(dot(ba, ba), 1e-6);
    vec2 tt, yy;
    frustum_roots(ro, rd, pa, pb, ra, rb, tt, yy);
    bool hit = false;
    for (int k = 0; k < 2; k++) {
        float tk = (k == 0) ? tt.x : tt.y;
        float yk = (k == 0) ? yy.x : yy.y;
        // Slack on the span: the pleats move the surface a little either way
        if (yk < -0.06 || yk > 1.06 || tk < ROBE_TMIN || tk >= t) continue;
        // Two Newton steps from the smooth frustum onto the pleated cloth. A
        // grazing ray has no usable slope; it keeps the smooth hit.
        for (int it = 0; it < 2; it++) {
            float d0 = robe_cloth(ro + rd * tk, pa, ba, m0, ra, rb, f0, f1, c, yaw, hem_yaw, flutter);
            float d1 = robe_cloth(ro + rd * (tk + 0.01), pa, ba, m0, ra, rb, f0, f1, c, yaw, hem_yaw, flutter);
            float dd = (d1 - d0) * 100.0;
            tk += (abs(dd) > 0.15) ? clamp(-d0 / dd, -0.06, 0.06) : 0.0;
        }
        vec3 p = ro + rd * tk;
        yk = dot(p - pa, ba) / m0;
        if (yk < 0.0 || yk > 1.0 || tk < ROBE_TMIN || tk >= t) continue;
        float span = 1.0;
        if (is_hem) {
            vec2 rel = p.xy - pb.xy;
            span = robe_hem_cut(atan(rel.y, rel.x), hem_yaw, flutter);
            // Cut away below the wave; a notch shows the lining of the far wall.
            if (yk > span) continue;
        }
        t = tk;
        n = frustum_normal(p, pa, pb, mix(slope_a, slope_b, yk));
        f = mix(f0, f1, yk / span);
        hit = true;
    }
    return hit;
}

// The hood and the face inside it, in the body frame (origin at the wisp
// centre, x forward). `aux` is how close to the opening's rim a hood hit is
// (the cosine to the opening axis) or the brightness of the face pattern.
bool hood_trace(vec3 bro, vec3 brd, float scale, inout float t, inout vec3 bn, inout float part, inout float aux) {
    bool hit = false;
    vec3 hc = HOOD_CENTER * scale;
    vec3 hrad = HOOD_RADII * scale;
    vec3 hro = to_hood(bro - hc);
    vec3 hrd = to_hood(brd);
    vec2 tt = ellipsoid_roots(hro, hrd, hrad);
    for (int k = 0; k < 2; k++) {
        float tk = (k == 0) ? tt.x : tt.y;
        if (tk < ROBE_TMIN || tk >= t) continue;
        vec3 p = hro + hrd * tk;
        // The opening: a cone from the hood's centre toward the front. What it
        // cuts from the near wall leaves the far wall's lining to be seen.
        float open = dot(from_hood(p * inversesqrt(max(dot(p, p), 1e-8))), HOOD_OPEN_AXIS);
        if (open > HOOD_OPEN_COS) continue;
        t = tk;
        vec3 g = p / (hrad * hrad);
        bn = from_hood(g * inversesqrt(max(dot(g, g), 1e-12)));
        part = ROBE_PART_HOOD;
        aux = open;
        hit = true;
    }
    // The face: light on a disc facing forward inside the hood. Where the
    // pattern is dark the ray passes through.
    vec3 fc = FACE_CENTER * scale;
    if (abs(brd.x) > 1e-4) {
        float tf = (fc.x - bro.x) / brd.x;
        if (tf > ROBE_TMIN && tf < t) {
            vec3 q = bro + brd * tf;
            float face = robe_face((q.yz - fc.yz) / scale);
            if (face > 0.02) {
                t = tf;
                bn = vec3(1.0, 0.0, 0.0);
                part = ROBE_PART_FACE;
                aux = face;
                hit = true;
            }
        }
    }
    return hit;
}

// Nearest robe surface along the ray. For cloth, `aux` runs 0 at the shoulder
// ring to 1 at the (fluttering) hem edge, for the shading pass to place seams
// and pleats; see hood_trace for the hood and face.
bool robe_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out int idx, out float part, out float aux) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    idx = 0;
    part = ROBE_PART_CLOTH;
    aux = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_WISPS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 w = wisps[i];
        if (w.w < 0.5) continue;
        float scale = 0.82 + 0.18 * fract(w.w);
        vec3 c = w.xyz;

        // A dying wisp fills out until it bursts, and then there is no robe left
        // to draw until it respawns.
        float death_t = robe_fx[i].y;
        if (death_burst(death_t)) continue;
        float swell = death_swell(death_t);

        // Hood peak to a hem trailing its full reach, x scale
        if (!bounds_hit(ro, rd, c, 1.3 * scale * swell, t)) continue;

        float yaw = robes[i].w;
        vec3 fwd = vec3(cos(yaw), sin(yaw), 0.0);

        vec3 bn = vec3(0.0, 0.0, 1.0);
        float bpart = ROBE_PART_CLOTH;
        float baux = 0.0;
        if (hood_trace(to_body(ro - c, fwd), to_body(rd, fwd), scale * swell, t, bn, bpart, baux)) {
            n = from_body(bn, fwd);
            idx = i;
            part = bpart;
            aux = baux;
            hit = true;
        }
        // Trace in the space where the cross-section is round; the ray is no
        // longer unit length there, so parameters convert by its length.
        vec3 sro = robe_space(ro, c, fwd);
        vec3 srd = rd + fwd * (dot(rd, fwd) * (1.0 / ROBE_DEPTH - 1.0));
        float slen = length(srd);
        srd /= slen;

        vec3 shoulder = c + vec3(0.0, 0.0, ROBE_SHOULDER_Z * scale);
        vec3 waist = robe_space(robe_waists[i].xyz, c, fwd);
        vec3 hem = robe_space(robes[i].xyz, c, fwd);
        float r_sh = ROBE_R_SHOULDER * scale * swell;
        float r_wa = ROBE_R_WAIST * scale * swell;
        float r_he = ROBE_R_HEM * scale * swell;
        float hem_yaw = robe_waists[i].w;
        float flutter = robe_fx[i].x;
        // The two walls meet at the waist with the mean of their slopes
        float slope_up = frustum_slope(shoulder, waist, r_sh, r_wa);
        float slope_lo = frustum_slope(waist, hem, r_wa, r_he);
        float slope_mid = 0.5 * (slope_up + slope_lo);

        float st = t * slen;
        vec3 sn = n;
        float sf = 0.0;
        bool seg = robe_segment(sro, srd, shoulder, waist, r_sh, r_wa, 0.0, ROBE_WAIST_F,
                                slope_up, slope_mid, c, yaw, hem_yaw, flutter, false, st, sn, sf);
        seg = robe_segment(sro, srd, waist, hem, r_wa, r_he, ROBE_WAIST_F, 1.0,
                           slope_mid, slope_lo, c, yaw, hem_yaw, flutter, true, st, sn, sf) || seg;
        if (!seg) continue;
        t = st / slen;
        // Normals come back through the inverse transpose of the stretch
        n = normalize(sn + fwd * (dot(sn, fwd) * (ROBE_DEPTH - 1.0)));
        idx = i;
        part = ROBE_PART_CLOTH;
        aux = sf;
        hit = true;
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Cast orbs: the spell in a wisp's hand
//
// Every wisp winding a spell up holds an orb out along its aim, and the orb is
// the whole telegraph: its colour names the spell, its size and its heat say
// how far the wind-up has come, and where it points is where the spell is
// going. That is what makes a cast answerable -- an opponent who can read
// "heavy orb, nearly full, pointed at me" has time to break line of sight,
// and one who cannot is only guessing.
//
// The shapes are the spell's own, so the orb rehearses what is about to
// happen: a lance tapers to a point along the aim, an orb swells round and
// heavy, a bolt gathers a column toward the sky it falls out of. Held beams
// keep an orb too, at full charge, and pour out of it.

// How big the orb is: per spell at full charge, scaled back while it fills. The
// floor is high enough that a wind-up is a thing in a hand from the first
// frame -- an orb that starts as a speck is a tell nobody reads in time -- and
// the growth from there is what says how much of it is left.
float cast_orb_radius(float code, float charge) {
    float base = 0.150;                     // friendly heal
    if (code < 1.5)      base = 0.105;      // missile: small and quick
    else if (code < 2.5) base = 0.215;      // orb: heavy enough to be read at range
    else if (code < 3.5) base = 0.115;      // blink
    else if (code < 4.5) base = 0.125;      // frost lance: the head of the spear
    else if (code < 5.5) base = 0.155;      // call lightning
    else if (code < 6.5) base = 0.130;      // thunderbolt
    return base * (0.60 + 0.40 * charge);
}

bool cast_orb_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out float code, out float charge) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    code = 0.0;
    charge = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_CASTS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 cs = wisp_cast[i];
        if (cs.w < 0.5) continue;
        float ch = wisp_aim[i].w;
        vec3 aim = wisp_aim[i].xyz;
        float r = cast_orb_radius(cs.w, ch);
        // Bounds cover the orb and the spike a lance grows ahead of it
        if (!bounds_hit(ro, rd, cs.xyz + aim * (r * 2.0), r * 4.0, t)) continue;
        float et;
        vec3 en;
        if (intersect_sphere(ro, rd, cs.xyz, r, 0.04, t, et, en)) {
            t = et; n = en; code = cs.w; charge = ch; hit = true;
        }
        // Frost lance: the charge tapers along the aim into the shape it is
        // about to fly as, the same stack of shrinking spheres the projectile
        // itself is drawn from.
        if (cs.w > 3.5 && cs.w < 4.5) {
            for (int k = 1; k < 4; k++) {
                vec3 c = cs.xyz + aim * (r * 1.35 * float(k)) * (0.4 + 0.6 * ch);
                if (intersect_sphere(ro, rd, c, r * (0.80 - 0.20 * float(k)), 0.04, t, et, en)) {
                    t = et; n = en; code = cs.w; charge = ch; hit = true;
                }
            }
        }
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Projectiles

bool projectile_trace(vec3 ro, vec3 rd, float tmax, out float t, out vec3 n, out float type) {
    t = tmax;
    n = vec3(0.0, 0.0, 1.0);
    type = 0.0;
    bool hit = false;
    for (uint m = marked(objects_here, TILE_PROJ); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 p = projectiles[i];
        if (p.w < 0.5) continue;
        float ptype = floor(p.w);
        float radius = fract(p.w);
        float pt;
        vec3 pn;
        if (ptype > 1.5 && ptype < 2.5) {
            // Orb: pulsing sphere
            radius *= 1.0 + 0.08 * sin(WORLD_T * 9.0 + p.x);
            if (intersect_sphere(ro, rd, p.xyz, radius, 0.04, t, pt, pn)) {
                t = pt; n = pn; type = ptype; hit = true;
            }
        } else if (ptype > 3.5) {
            // Frost lance: spear head with a tapering shaft behind it.
            vec3 dir = normalize(proj_vel[i].xyz + vec3(1e-4));
            if (!bounds_hit(ro, rd, p.xyz - dir * 0.6, 1.1, t)) continue;
            if (intersect_sphere(ro, rd, p.xyz, radius, 0.04, t, pt, pn)) {
                t = pt; n = pn; type = ptype; hit = true;
            }
            for (int k = 1; k < 4; k++) {
                vec3 c = p.xyz - dir * (radius * 1.5 * float(k));
                if (intersect_sphere(ro, rd, c, radius * (0.78 - 0.16 * float(k)), 0.04, t, pt, pn)) {
                    t = pt; n = pn; type = ptype; hit = true;
                }
            }
        } else {
            // Streaks elongated along velocity: approximate with sphere + small trailing sphere
            vec3 v = proj_vel[i].xyz;
            float sp = max(length(v), 1.0);
            vec3 dir = v / sp;
            if (intersect_sphere(ro, rd, p.xyz, radius, 0.04, t, pt, pn)) {
                t = pt; n = pn; type = ptype; hit = true;
            }
            if (intersect_sphere(ro, rd, p.xyz - dir * radius * 1.4, radius * 0.7, 0.04, t, pt, pn)) {
                t = pt; n = pn; type = ptype; hit = true;
            }
        }
    }
    return hit;
}

// ---------------------------------------------------------------------------
// Lighting

vec3 point_light(vec3 p, vec3 n, vec3 lp, vec3 col, float intensity, float range) {
    vec3 l = lp - p;
    float d2 = dot(l, l);
    float r2 = range * range;
    if (d2 > r2) return vec3(0.0);
    float window = 1.0 - d2 / r2;
    window *= window;
    float att = intensity / (1.0 + d2 * 0.9);
    float nd = max(dot(n, l * inversesqrt(max(d2, 1e-6))), 0.0);
    return col * att * window * (0.18 + 0.82 * nd);
}

vec3 sky_color(vec3 rd) {
    float h = clamp(rd.z, -1.0, 1.0);
    vec3 horizon = vec3(0.085, 0.075, 0.140);
    vec3 zenith = vec3(0.010, 0.012, 0.030);
    vec3 col = mix(horizon, zenith, pow(max(h, 0.0), 0.5));
    // faint nebula band
    float band = exp(-abs(rd.y * 0.75 + rd.z * 0.6 - 0.12) * 5.0) * 0.06;
    col += vec3(0.30, 0.18, 0.45) * band * max(h, 0.0);
    // stars
    if (h > 0.02) {
        vec3 sd = rd * 240.0;
        vec3 cell = floor(sd);
        float hs = hash13(cell);
        if (hs > 0.992) {
            vec3 f = fract(sd) - 0.5;
            float star = 1.0 - smoothstep(0.0, 0.18, length(f));
            float tw = 0.7 + 0.3 * sin(WORLD_T * (2.0 + hs * 4.0) + hs * 40.0);
            col += vec3(0.9, 0.92, 1.0) * star * tw * smoothstep(0.02, 0.2, h) * 1.4;
        }
    }
    // moon
    float md = dot(rd, MOON_DIR);
    col += vec3(0.95, 0.95, 1.0) * smoothstep(0.9993, 0.9998, md) * 2.2;
    col += vec3(0.30, 0.32, 0.42) * pow(max(md, 0.0), 24.0) * 0.25;
    return col;
}

// Lane region: which team's corridor is this point in, and how strongly
float lane_team(vec3 p, out float strength) {
    float r = length(p.xy);
    float ang = atan(p.y, p.x);
    float best = 1.0;
    float best_diff = 10.0;
    for (int i = 0; i < 3; i++) {
        float ta = 1.5707963 + float(i) * 2.0943951;
        float d = abs(mod(ang - ta + 3.14159265, 6.28318530) - 3.14159265);
        if (d < best_diff) { best_diff = d; best = float(i + 1); }
    }
    strength = smoothstep(12.0, 22.0, r);
    return best;
}

// ---------------------------------------------------------------------------

void main() {
    vec3 ro = ray_origin;
    vec3 rd = normalize(ray_dir);

    vec2 screen = vec2(dot(ray_dir, view_right.xyz) * view_right.w, dot(ray_dir, view_up.xyz) * view_up.w) * 0.5 + 0.5;
    ivec2 tile = clamp(ivec2(floor(screen * vec2(float(TILES_X), float(TILES_Y)))), ivec2(0), ivec2(TILES_X - 1, TILES_Y - 1));
    int tile_index = tile.y * TILES_X + tile.x;
    rocks_here = rock_tiles[tile_index];
    objects_here = object_tiles[tile_index];
    lights_here = light_tiles[tile_index];

    float hit_t;
    vec3 hit_n;
    int mat;
    world_trace(ro, rd, hit_t, hit_n, mat);
    float best = hit_t;

    float st;
    vec3 sn;
    if (solid_trace(ro, rd, best, st, sn)) {
        best = st; hit_n = sn; mat = MAT_SOLID;
    }

    int py_idx = 0;
    vec3 py_local = vec3(0.0);
    vec2 py_mat = vec2(1.0, 0.0);
    float pyt;
    vec3 pyn;
    if (pylon_trace(ro, rd, best, pyt, pyn, py_idx, py_local, py_mat)) {
        best = pyt; hit_n = pyn; mat = MAT_PYLON;
    }

    int cr_idx = 0;
    float cr_part = 0.0;
    vec3 cr_local = vec3(0.0);
    float crt;
    vec3 crn;
    if (crusher_trace(ro, rd, best, crt, crn, cr_idx, cr_part, cr_local)) {
        best = crt; hit_n = crn; mat = MAT_CRUSHER;
    }

    int rk_idx = 0;
    float rkt;
    vec3 rkn;
    if (rock_trace(ro, rd, best, rkt, rkn, rk_idx)) {
        best = rkt; hit_n = rkn; mat = MAT_ROCK;
    }

    int mn_idx = 0;
    float mn_part = 0.0;
    float mnt;
    vec3 mnn;
    if (minion_trace(ro, rd, best, mnt, mnn, mn_idx, mn_part)) {
        best = mnt; hit_n = mnn; mat = MAT_MINION;
    }

    float wisp_team = 0.0, wisp_hp = 1.0, wisp_part = 0.0;
    float wt;
    vec3 wn;
    if (wisp_trace(ro, rd, best, wt, wn, wisp_team, wisp_hp, wisp_part)) {
        best = wt; hit_n = wn; mat = MAT_WISP;
    }

    int robe_idx = 0;
    float robe_part = 0.0, robe_aux = 0.0;
    float rt;
    vec3 rn;
    if (robe_trace(ro, rd, best, rt, rn, robe_idx, robe_part, robe_aux)) {
        best = rt; hit_n = rn; mat = MAT_ROBE;
    }

    float proj_type = 0.0;
    float pt;
    vec3 pn;
    if (projectile_trace(ro, rd, best, pt, pn, proj_type)) {
        best = pt; hit_n = pn; mat = MAT_PROJ;
    }

    float cast_code = 0.0, cast_charge = 0.0;
    float cot;
    vec3 con;
    if (cast_orb_trace(ro, rd, best, cot, con, cast_code, cast_charge)) {
        best = cot; hit_n = con; mat = MAT_CAST_ORB;
    }

    // Hand orb (first person focus)
    if (marked(objects_here, TILE_HAND) != 0u) {
        float ht;
        vec3 hn;
        if (intersect_sphere(ro, rd, hand_pos.xyz, 0.028 * hand_pos.w, 0.02, best, ht, hn)) {
            best = ht; hit_n = hn; mat = MAT_HAND;
        }
    }

    int pk_idx = 0;
    float pk_part = 0.0;
    float pkt;
    vec3 pkn;
    if (pick_trace(ro, rd, best, pkt, pkn, pk_idx, pk_part)) {
        best = pkt; hit_n = pkn; mat = MAT_PICK;
    }

    hit_t = best;
    vec3 hp = ro + rd * hit_t;
    // Surfaces are two-sided; remember which side we are on for the robe lining.
    float backface = (dot(hit_n, rd) > 0.0) ? 1.0 : 0.0;
    if (backface > 0.5) hit_n = -hit_n;

    float glow_tmax = (mat == MAT_SKY) ? 400.0 : hit_t;

    // --- Volumetric-ish glows (wisps, projectiles, impacts, ore) -------------
    vec3 aura = vec3(0.0);
    for (uint m = marked(objects_here, TILE_WISPS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 w = wisps[i];
        if (w.w < 0.5) continue;
        float team = floor(w.w);
        float hpv = fract(w.w);

        // The burst: the light that was inside thrown wide and out in a tenth of
        // a second, blooming from the point the face was lighting a moment ago so
        // the one reads as becoming the other.
        float death_t = robe_fx[i].y;
        float pop = death_pop_frac(death_t);
        if (pop > 0.0 && pop < 1.0) {
            float fade = 1.0 - pop;
            float flash = corona(ro, rd, glow_tmax, wisp_glow_center(w), 0.8 + 1.2 * pop) * fade * fade;
            aura += team_tint(team) * flash * 3.5;
            aura += vec3(1.0) * flash * fade * 1.2;
        }
        if (death_burst(death_t)) continue;

        // The face lights the air around the hood, wider and harder as a dying
        // wisp fills out
        vec3 c = wisp_glow_center(w);
        float g = corona(ro, rd, glow_tmax, c, (0.55 + 0.15 * hpv) * death_swell(death_t)) * (0.5 + 0.5 * hpv);
        aura += team_tint(team) * g * (0.55 + 0.2 * sin(WORLD_T * 3.4 + float(i))) * (1.0 + death_glow(death_t));
        aura += team_core(team) * g * 0.18;
    }
    // Cast orbs: the spell's light gathering in the hand, and the tell that
    // says where it is pointed. Each tell is shaped like what the spell will
    // do -- a missile's stutters, an orb's droops the way it will be lobbed, a
    // lance's runs dead straight and far, a bolt's climbs to the sky -- so the
    // spell is readable before the colour is, at any range the glow carries.
    for (uint m = marked(objects_here, TILE_CASTS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 cs = wisp_cast[i];
        if (cs.w < 0.5) continue;
        float code = cs.w;
        float charge = wisp_aim[i].w;
        vec3 orb = cs.xyz;
        vec3 aim = wisp_aim[i].xyz;
        vec3 tint = spell_tint(code);
        float r = cast_orb_radius(code, charge);
        float t = WORLD_T + float(i) * 2.1;
        // How far along the aim the tell reaches, and how far the halo throws
        float reach = 0.6 + 2.4 * charge;
        float halo = corona(ro, rd, glow_tmax, orb, r * 3.2 + charge * 0.22);
        aura += tint * halo * (0.7 + 1.5 * charge);
        // The last quarter of a wind-up runs white, so the moment before a
        // release is unmistakable even when the colour has washed out. A held
        // beam never gets it: it would be on for the whole beam and would cost
        // the orb the colour that says which beam it is.
        if (!spell_is_held(code)) {
            aura += vec3(1.0) * halo * smoothstep(0.70, 1.0, charge) * 0.9;
        }

        if (code < 1.5) {
            // Arcane Missile: a short dart, re-lit fourteen times a second
            float flicker = 0.55 + 0.45 * step(0.5, fract(t * 14.0));
            aura += tint * segment_glow(ro, rd, glow_tmax, orb, orb + aim * (reach * 0.55), r * 0.9) * charge * flicker * 1.3;
        } else if (code < 2.5) {
            // Arcane Orb: the lob it will fly, sagging under its own weight,
            // and a slow heavy swell around the orb itself
            vec3 prev = orb;
            for (int k = 1; k <= 3; k++) {
                float f = float(k) / 3.0;
                vec3 node = orb + aim * (reach * f) - vec3(0.0, 0.0, reach * f * f * 0.55);
                aura += tint * segment_glow(ro, rd, glow_tmax, prev, node, r * 1.1) * charge * 0.7;
                prev = node;
            }
            aura += tint * corona(ro, rd, glow_tmax, orb, r * (4.2 + 1.4 * sin(t * 3.2))) * charge * 0.45;
        } else if (code < 3.5) {
            // Blink: nothing thrown and nowhere aimed, just a flash winding up
            aura += vec3(1.0) * halo * charge * 1.2;
        } else if (code < 4.5) {
            // Frost Lance: dead straight and the longest reach on the bar,
            // with the air shivering along it
            float shimmer = 0.75 + 0.25 * sin(t * 11.0) * sin(t * 7.3);
            aura += tint * segment_glow(ro, rd, glow_tmax, orb, orb + aim * (reach * 1.5), r * 0.75) * charge * shimmer * 1.5;
        } else if (code < 5.5) {
            // Call Lightning: a column reaching for the sky the bolt comes out
            // of, crackling as it fills, plus the line that says whose head it
            // is going to land on
            vec3 top = orb + vec3(0.0, 0.0, 1.6 + 6.0 * charge);
            float crackle = 0.6 + 0.4 * step(0.5, fract(t * 9.0 + hash13(orb) * 10.0));
            aura += tint * segment_glow(ro, rd, glow_tmax, orb, top, 0.11 + 0.10 * charge) * charge * crackle * 1.1;
            aura += tint * segment_glow(ro, rd, glow_tmax, orb, orb + aim * reach, r * 0.6) * charge * 0.55;
        } else if (code < 6.5) {
            // Thunderbolt: no wind-up to show, so the orb simply crackles for
            // as long as the beam pouring out of it is lit
            float crackle = 0.7 + 0.3 * sin(t * 18.0) * sin(t * 13.0);
            aura += tint * halo * charge * crackle * 0.9;
        } else {
            // Friendly Heal: the only orb that promises nobody harm, so it
            // breathes instead of crackling
            float breathe = 0.65 + 0.35 * sin(t * 5.0);
            aura += tint * corona(ro, rd, glow_tmax, orb, r * 4.2) * charge * breathe * 0.6;
        }
    }
    for (uint m = marked(objects_here, TILE_PROJ); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 p = projectiles[i];
        if (p.w < 0.5) continue;
        float ptype = floor(p.w);
        float radius = fract(p.w);
        vec3 tint = spell_tint(ptype);
        aura += tint * corona(ro, rd, glow_tmax, p.xyz, radius * 3.0) * 0.9;
        vec3 v = proj_vel[i].xyz;
        float trail_len = (ptype > 1.5 && ptype < 2.5) ? 0.5 : ((ptype > 3.5) ? 2.6 : 1.8);
        vec3 tail = p.xyz - normalize(v + vec3(1e-4)) * trail_len;
        aura += tint * segment_glow(ro, rd, glow_tmax, tail, p.xyz, radius * 1.6) * 0.55;
    }
    for (uint m = marked(objects_here, TILE_IMPACTS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 im = impacts[i];
        if (im.w < 0.5) continue;
        float itype = floor(im.w);
        float age = fract(im.w);
        float grow = 1.0 - age;
        // Blast size tracks the spell's splash radius.
        float rad = 0.25 + 0.9 * grow;
        if (itype > 1.5 && itype < 2.5)      rad = 0.8 + 5.4 * grow;   // orb
        else if (itype < 1.5)                rad = 0.35 + 2.0 * grow;  // missile pop
        else if (itype > 4.5 && itype < 5.5) rad = 0.6 + 2.6 * grow;   // lightning ground flash
        vec3 tint = spell_tint(itype);
        float g = corona(ro, rd, glow_tmax, im.xyz, rad) * age * age;
        aura += tint * g * 1.6;
        aura += vec3(1.0) * g * age * 0.6;
    }
    // Gust runes: a faint updraft standing on each, so one is readable from
    // across a lane and not just from on top of it.
    for (uint m = marked(objects_here, TILE_PADS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 pd = pads[i];
        if (pd.w < 0.5) continue;
        float s = pad_strength(fract(pd.w));
        vec3 tint = pad_tint(floor(pd.w));
        float rise = 1.3 + 0.3 * sin(WORLD_T * 3.1 + pd.x);
        aura += tint * segment_glow(ro, rd, glow_tmax, pd.xyz, pd.xyz + vec3(0.0, 0.0, rise), 0.35) * 0.35 * s;
        aura += tint * corona(ro, rd, glow_tmax, pd.xyz + vec3(0.0, 0.0, 0.1), PAD_RADIUS * 0.8) * 0.30 * s;
    }
    if (marked(objects_here, TILE_HAND) != 0u) {
        vec3 ht = mix(hand_core(), hand_tint(), 0.5);
        aura += ht * corona(ro, rd, glow_tmax, hand_pos.xyz, 0.06 * hand_pos.w) * (0.35 + 0.9 * fx.w + 0.35 * hand_cast.y);
    }
    // A pick's head glows a little always and flares where it bites.
    for (uint m = marked(objects_here, TILE_PICKS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        float s = pick_a[i].w;
        if (s < 0.01) continue;
        float heat = pick_c[i].w;
        vec3 head = pick_b[i].xyz + pick_c[i].xyz * (0.08 * s);
        vec3 pt = mix(team_core(pick_b[i].w), team_tint(pick_b[i].w), 0.5);
        aura += pt * corona(ro, rd, glow_tmax, head, (0.05 + 0.07 * heat) * s) * (0.25 + 1.1 * heat);
    }
    // Pylons: the ore inside lights the air around a standing tower, dimming as
    // mass is chipped off, so how far a fight has got is visible from the far
    // end of a lane through smoke and glare.
    for (uint m = marked(objects_here, TILE_ORE_GLOW); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        float standing = pylon_bound[i].w;
        if (standing <= 0.002) continue;
        vec3 tint = ore_tint(pylon_glow_ore(i));
        float h = pylon_shape[i].x;
        vec3 c = pylons[i].xyz + vec3(0.0, 0.0, h * 0.55);
        float pulse = 0.80 + 0.20 * sin(WORLD_T * 1.7 + float(i));
        aura += tint * corona(ro, rd, glow_tmax, c, pylon_shape[i].y * 1.2) * 0.22 * standing * pulse;
    }
    // Ore going through the rolls lights the hopper from below.
    for (uint m = marked(objects_here, TILE_CRUSHERS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        float spin = crusher_fx[i].x;
        if (spin < 0.05 || crusher_fx[i].w < 0.0) continue;
        float flick = 0.75 + 0.25 * sin(WORLD_T * 41.0 + float(i)) * sin(WORLD_T * 27.0);
        aura += ore_tint(crusher_fx[i].w) * corona(ro, rd, glow_tmax + 0.4, crusher_nip(i), 0.45) * spin * flick * 0.8;
    }
    aura += vacuum_glow(ro, rd, glow_tmax);

    if (marked(objects_here, TILE_MARK) != 0u) aura += target_mark_glow(ro, rd, glow_tmax, target_mark.xyz, target_mark.w);

    // --- Lightning: a jagged bolt from well above the walls onto the target ---
    for (uint m = marked(objects_here, TILE_LIGHTNING); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 L = lightning[i];
        if (L.w < 0.005) continue;
        float life = L.w;                             // 1 fresh -> 0 gone
        float spike = smoothstep(0.8, 1.0, life);     // the first ~90 ms
        float glow = life * life * 1.6 + spike * 2.4;
        vec3 ground = L.xyz;
        vec3 top = ground + vec3(0.0, 0.0, 40.0);
        aura += vec3(0.55, 0.78, 1.00) * spike * 0.05;   // the sky blinks wherever the player is looking
        // Joints stray up to 1.5 m and the side branch another 5.
        if (!ray_near(ro, rd, top, ground, 6.8)) continue;
        // The path re-rolls a few times a second so the bolt crackles rather
        // than standing still while it fades.
        float roll = floor(WORLD_T * 22.0) + float(i) * 17.0;
        vec3 core = vec3(0.96, 0.98, 1.00);
        vec3 tint = vec3(0.55, 0.78, 1.00);
        vec3 prev = top;
        for (int k = 1; k <= 6; k++) {
            float f = float(k) / 6.0;
            vec3 node = mix(top, ground, f);
            if (k < 6) {
                float amp = 0.15 + 0.9 * sin(f * 3.14159);
                node.x += (hash13(vec3(roll, float(k), L.x)) - 0.5) * 2.0 * amp;
                node.y += (hash13(vec3(roll, float(k) + 7.0, L.y)) - 0.5) * 2.0 * amp;
            }
            // segment_glow brightens toward its second point: the impact end.
            aura += core * segment_glow(ro, rd, glow_tmax, prev, node, 0.16) * glow;
            if (k == 3) {
                // One side branch peeling off toward the ground.
                vec3 tip = node + vec3((hash13(vec3(roll, 31.0, L.x)) - 0.5) * 7.0,
                                       (hash13(vec3(roll, 37.0, L.y)) - 0.5) * 7.0, -5.0);
                aura += core * segment_glow(ro, rd, glow_tmax, node, tip, 0.08) * glow * 0.5;
            }
            prev = node;
        }
        // Wide soft halo down the whole column.
        aura += tint * segment_glow(ro, rd, glow_tmax, top, ground, 1.1) * glow * 0.35;
    }

    // --- Beams: a held arc from the caster to whatever it lands on ---
    for (uint m = marked(objects_here, TILE_BEAMS); m != 0u; m &= m - 1u) {
        int i = findLSB(int(m));
        vec4 B = beams[i];
        if (B.w < 0.5) continue;
        vec3 core = beam_core(B.w);
        vec4 E = beam_ends[i];
        aura += core * arc_glow(ro, rd, glow_tmax, B.xyz, E.xyz, 0.07, 0.35, float(i));
        // The far end burns: hotter and wider on flesh than on stone.
        float flare = 0.10 + 0.10 * E.w + 0.03 * sin(WORLD_T * 47.0 + float(i));
        vec3 to_end = E.xyz - ro;
        float t_end = clamp(dot(to_end, rd), 0.04, glow_tmax);
        float d_end = length(ro + rd * t_end - E.xyz);
        float end_glow = 1.0 - smoothstep(flare, flare * 6.0, d_end);
        aura += core * end_glow * end_glow * (1.6 + 1.2 * E.w);
        // Chains fork from the landing point to nearby bodies.
        for (int c = 0; c < 2; c++) {
            vec4 C = beam_chains[i * 2 + c];
            if (C.w < 0.5) continue;
            aura += core * arc_glow(ro, rd, glow_tmax, E.xyz, C.xyz, 0.04, 0.5, float(i) * 3.0 + float(c) + 1.0) * 0.7;
        }
    }

    // --- Sky ---------------------------------------------------------------
    if (mat == MAT_SKY) {
        vec3 col = sky_color(rd) + aura;
        col = 1.0 - exp(-col * 1.5);
        frag_color = vec4(col, 1.0);
        return;
    }

    // --- Surface shading ---------------------------------------------------
    vec3 sky_here = sky_color(vec3(rd.x, rd.y, 0.02));
    vec3 albedo = vec3(0.4);
    vec3 emissive = vec3(0.0);
    float spec_pow = 0.0;
    float spec_amt = 0.0;

    if (mat == MAT_FLOOR) {
        float r = length(hp.xy);
        float strength;
        float lt = lane_team(hp, strength);
        vec3 stone = vec3(0.36, 0.36, 0.40);
        vec3 tint = team_tint(lt);
        albedo = mix(stone, stone * 0.7 + tint * 0.34, strength * 0.7);
        // 2 m grid, fading with distance
        vec2 g = abs(fract(hp.xy * 0.5) - 0.5);
        float line = 1.0 - smoothstep(0.0, 0.025, min(g.x, g.y));
        float fade = 1.0 - smoothstep(12.0, 45.0, hit_t);
        albedo *= 1.0 - 0.35 * line * fade;
        // Plaza rings
        float ring = 1.0 - smoothstep(0.0, 0.18, abs(r - 12.0));
        ring += 1.0 - smoothstep(0.0, 0.12, abs(r - 5.0));
        emissive += vec3(0.55, 0.50, 0.80) * ring * 0.10 * fade;
        // Pylon aprons: a ring of ore dust the colour of what the tower is made
        // of, scuffed and darkened where the rock has been worked, and a bright
        // rim that says how much of the tower is still up.
        for (int i = 0; i < NPYLON; i++) {
            vec2 d = hp.xy - pylons[i].xy;
            float od = length(d);
            float radius = pylon_bound[i].z * 1.35;
            if (od < radius + 0.4) {
                vec3 otint = ore_tint(pylon_glow_ore(i));
                float standing = pylon_bound[i].w;
                float disc = 1.0 - smoothstep(radius - 0.5, radius, od);
                // Dust from what has come off: heavier the more has been mined.
                float dust = disc * (0.25 + 0.55 * (1.0 - standing));
                albedo = mix(albedo, albedo * 0.5 + otint * 0.20, dust);
                float edge = 1.0 - smoothstep(0.0, 0.16, abs(od - radius));
                emissive += otint * edge * 0.30 * standing;
            }
        }
        // Crusher aprons: a team-coloured arc round each machine, at about the
        // range it is easy to shoot rocks in from. fx.z is the local team, and
        // only its own arc gets the bright pulse, so "bring it here" is your
        // porch and not a rival's.
        for (int t = 0; t < 3; t++) {
            float od = length(hp.xy - crushers[t].xy);
            if (od > 7.0) continue;
            float home = 1.0 - step(0.5, abs(fx.z - crusher_fx[t].z));
            float disc = 1.0 - smoothstep(5.6, 6.4, od);
            float edge = 1.0 - smoothstep(0.0, mix(0.14, 0.22, home), abs(od - 6.4));
            float pulse = mix(1.0, 0.85 + 0.15 * sin(WORLD_T * 1.8 + float(t) * 2.094), home);
            vec3 dtint = team_tint(crusher_fx[t].z);
            albedo = mix(albedo, albedo * 0.5 + dtint * 0.5, disc * mix(0.22, 0.38, home));
            emissive += dtint * edge * pulse * mix(0.40, 0.75, home);
        }
        // Gust runes: a bright rim and three arms of wind turning inside it.
        for (int i = 0; i < NPAD; i++) {
            vec4 pd = pads[i];
            if (pd.w < 0.5) continue;
            vec2 d = hp.xy - pd.xy;
            float pr = length(d);
            if (pr > PAD_RADIUS + 0.1 || abs(hp.z - pd.z) > 0.2) continue;
            float s = pad_strength(fract(pd.w));
            vec3 ptint = pad_tint(floor(pd.w));
            float rim = 1.0 - smoothstep(0.0, 0.07, abs(pr - PAD_RADIUS * 0.92));
            float ang = atan(d.y, d.x);
            float arms = smoothstep(0.55, 0.95, sin(3.0 * ang - pr * 7.0 + WORLD_T * 6.0));
            arms *= smoothstep(0.1, 0.3, pr) * (1.0 - smoothstep(PAD_RADIUS * 0.75, PAD_RADIUS * 0.9, pr));
            emissive += ptint * (rim * 1.1 + arms * 0.7) * s;
        }
        spec_pow = 24.0;
        spec_amt = 0.10;
    } else if (mat == MAT_WALL) {
        float strength;
        float lt = lane_team(hp, strength);
        vec3 tint = team_tint(lt);
        albedo = vec3(0.30, 0.30, 0.35);
        // Horizontal courses
        float course = smoothstep(0.0, 0.04, abs(fract(hp.z * 0.8) - 0.5) - 0.46);
        albedo *= 0.85 + 0.15 * course;
        // Glowing trim band
        float band = 1.0 - smoothstep(0.0, 0.10, abs(hp.z - 2.3) - 0.06);
        band += (1.0 - smoothstep(0.0, 0.06, abs(hp.z - 0.35) - 0.03)) * 0.6;
        emissive += mix(vec3(0.55, 0.50, 0.85), tint, strength) * band * 0.55;
        spec_pow = 12.0;
        spec_amt = 0.06;
    } else if (mat == MAT_SOLID) {
        albedo = vec3(0.34, 0.31, 0.30);
        // darken near the floor for cheap contact shading
        albedo *= 0.75 + 0.25 * smoothstep(0.0, 0.5, hp.z);
        emissive += vec3(0.45, 0.42, 0.70) * (1.0 - smoothstep(0.0, 0.08, abs(fract(hp.z * 1.0 + 0.5) - 0.5) - 0.44)) * 0.12;
        spec_pow = 16.0;
        spec_amt = 0.08;
    } else if (mat == MAT_PYLON) {
        vec4 sh = pylon_shape[py_idx];
        // One ore for the whole tower: a tower is one team's rock, and the
        // centre is gold or it is whoever is raising theirs.
        float ore = pylon_glow_ore(py_idx);
        vec3 tint = ore_tint(ore);
        vec3 stone = ore_stone(ore);
        float node_r = max(pylon_bound[py_idx].y, 0.5);
        float bump = py_mat.x;      // 1 bump .. 0 last-stand core
        float chewed = py_mat.y;    // 0 whole .. 1 about to break off

        // Grain, and the fine half of it as a bump on the normal: the grid
        // carries the lumps, this carries the grit it is too coarse for.
        float gscale = PYLON_GRAIN_FREQ / node_r;
        vec3 gq = py_local * gscale + vec3(sh.z, sh.z * 0.3, -sh.z);
        vec4 g_lo = pylon_vnoise_d(gq);
        vec4 g_hi = pylon_vnoise_d(gq * 2.13);
        float grain = g_lo.x * 0.65 + g_hi.x * 0.35;
        float pys = sin(pylons[py_idx].w);
        float pyc = cos(pylons[py_idx].w);
        vec3 gw = unrot_z(g_hi.yzw, pys, pyc) * (gscale * 2.13 * 0.70 * pylon_bound[py_idx].y * TOWER_GRAIN_AMP);
        hit_n = normalize(hit_n + (gw - hit_n * dot(gw, hit_n)) * (1.0 + chewed));
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);

        float vein = pylon_vein(py_local, sh.z);
        float scar = pylon_scar(py_idx, py_local);

        // Last-stand stick: darker, stripped, still the ore of whoever holds it.
        vec3 core_albedo = mix(stone * (0.42 + 0.22 * grain), tint * 0.35, 0.20);
        vec3 core_emissive = tint * (0.04 + 0.20 * vein);

        // Rock that has been chewed on is paler, rawer and lit from inside:
        // a bump that is about to break off says so before it goes.
        float raw = max(scar, chewed * 0.65);
        vec3 rock_albedo = stone * (0.55 + 0.70 * grain);
        rock_albedo = mix(rock_albedo, tint * 0.55, 0.18 + 0.50 * vein);
        rock_albedo = mix(rock_albedo, rock_albedo * 0.55 + vec3(0.38, 0.32, 0.26), raw * 0.70);
        vec3 rock_emissive = tint * (0.10 + 1.55 * vein);
        rock_emissive += tint * scar * (0.55 + 2.4 * vein);
        rock_emissive += tint * chewed * (0.10 + 1.6 * vein);
        rock_emissive += tint * pow(1.0 - ndv, 2.4) * (0.22 + 0.65 * vein);

        albedo = mix(core_albedo, rock_albedo, bump);
        emissive += mix(core_emissive, rock_emissive, bump);
        spec_pow = mix(28.0, 14.0, bump);
        spec_amt = mix(0.16, 0.05 + 0.22 * raw + 0.10 * vein, bump);
    } else if (mat == MAT_ROCK) {
        vec4 rk = rocks[rk_idx];
        float ore = rock_fx[rk_idx].x;
        float seed = rock_fx[rk_idx].z * 8.0;
        float hot = rock_fx[rk_idx].w;
        vec3 tint = ore_tint(ore);
        // In the rock's own frame, so the grain and the seams turn with it.
        vec3 lp = quat_unrot(rock_rot[rk_idx], hp - rk.xyz) / rk.w;
        vec3 flat_n = quat_unrot(rock_rot[rk_idx], hit_n);
        vec4 grit = pylon_vnoise_d(lp * 3.1 + vec3(seed, -seed, seed * 0.5));
        vec3 bump = quat_rot(rock_rot[rk_idx], grit.yzw - flat_n * dot(grit.yzw, flat_n));
        hit_n = normalize(hit_n + bump * 0.16);
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
        // Broken edges catch the light, which is what makes twelve flat faces
        // read as rock and not as a die.
        float edge = 1.0 - smoothstep(0.015, 0.11, rock_edge(rk_idx, lp) + (grit.x - 0.5) * 0.06);
        float facet = 0.80 + 0.40 * hash13(floor(flat_n * 7.0) + seed);
        float vein = pylon_vein(lp * 1.6, seed);
        albedo = ore_stone(ore) * (0.60 + 0.70 * grit.x) * facet;
        albedo = mix(albedo, albedo * 1.5 + tint * 0.12, edge * 0.7);
        emissive += tint * (0.10 + 1.25 * vein) * (0.55 + 0.45 * ndv) * (1.0 + 1.6 * hot);
        emissive += tint * edge * (0.14 + 0.55 * hot);
        spec_pow = 22.0;
        spec_amt = 0.12 + 0.14 * edge;
    } else if (mat == MAT_CRUSHER) {
        vec3 p = cr_local;
        float spin = crusher_fx[cr_idx].x;
        float ore = crusher_fx[cr_idx].w;
        vec3 ttint = team_tint(crusher_fx[cr_idx].z);
        float wear = pylon_vnoise(p * 7.0);
        if (cr_part > CR_PLATE - 0.5) {
            // The ramp: scraped bright down the middle where the ore slides.
            float lane = 1.0 - smoothstep(0.5, 1.5, abs(p.y));
            albedo = mix(vec3(0.15, 0.15, 0.17), vec3(0.42, 0.42, 0.45), lane * (0.35 + 0.65 * wear));
            float slat = abs(fract(p.z * 2.2) - 0.5);
            albedo *= 0.72 + 0.28 * smoothstep(0.02, 0.06, slat);
            spec_pow = 30.0; spec_amt = 0.25 * lane;
        } else if (cr_part > CR_ROLL - 0.5) {
            // Steel, bright on the teeth and dark between them.
            float r = length(vec2(abs(p.y) - CR_ROLL_Y, p.z - CR_ROLL_Z));
            float top = smoothstep(0.31, 0.40, r);
            albedo = mix(vec3(0.22, 0.22, 0.24), vec3(0.66, 0.65, 0.64), top) * (0.7 + 0.5 * wear);
            spec_pow = 40.0; spec_amt = 0.5 * top;
        } else {
            float inside = 1.0 - step(CR_HALF - 0.11, max(abs(p.x), abs(p.y)));
            albedo = mix(vec3(0.17, 0.17, 0.20), vec3(0.30, 0.29, 0.29), inside) * (0.65 + 0.6 * wear);
            // Bolts along the seams of the case.
            vec2 face = abs(hit_n.z) < 0.5 ? vec2(abs(p.x) > abs(p.y) ? p.y : p.x, p.z) : p.xy;
            vec2 bolt = vec2(abs(face.x) - 1.24, fract(face.y * 2.5) - 0.5);
            albedo += vec3(0.16) * (1.0 - smoothstep(0.03, 0.045, length(bolt * vec2(1.0, 0.4)))) * (1.0 - inside);
            // The team's light: along the rim, and round the window.
            float rim = 1.0 - smoothstep(0.02, 0.05, abs(p.z - CR_RIM_Z + 0.10));
            rim *= (1.0 - inside);
            float win = sd_box(vec3(p.y, p.z - 0.80, 0.0), vec3(CR_WIN, 1.0));
            float frame = (1.0 - smoothstep(0.02, 0.05, abs(win - 0.07))) * step(CR_HALF - 0.05, p.x);
            emissive += ttint * (rim * 0.8 + frame * (0.7 + 0.8 * spin));
            // Down in the throat it is lit by what the rolls have hold of.
            spec_pow = 24.0; spec_amt = 0.16;
        }
        if (ore >= 0.0) {
            float near_nip = exp(-3.2 * length(p - vec3(0.0, 0.0, CR_ROLL_Z + 0.2)));
            emissive += ore_tint(ore) * near_nip * spin * 1.5;
        }
        albedo *= 0.6 + 0.4 * smoothstep(0.0, 0.5, p.z);
    } else if (mat == MAT_MINION) {
        float ore = minions[mn_idx].w - 1.0;
        float seed = minion_fx[mn_idx].w * 8.0;
        float mhp = minion_fx[mn_idx].y;
        vec3 tint = ore_tint(ore);
        vec3 lp = (hp - minions[mn_idx].xyz) * 1.8;
        float e = 0.30;
        vec3 gn = vec3(
            pylon_grain(lp + vec3(e, 0.0, 0.0), 1.0, seed) - pylon_grain(lp - vec3(e, 0.0, 0.0), 1.0, seed),
            pylon_grain(lp + vec3(0.0, e, 0.0), 1.0, seed) - pylon_grain(lp - vec3(0.0, e, 0.0), 1.0, seed),
            pylon_grain(lp + vec3(0.0, 0.0, e), 1.0, seed) - pylon_grain(lp - vec3(0.0, 0.0, e), 1.0, seed));
        hit_n = normalize(hit_n + gn * 1.2);
        albedo = ore_stone(ore) * (0.70 + 0.45 * pylon_grain(lp, 1.0, seed));
        // The seams are the thing that is alive in it, so they are also the
        // health bar: a minion about to break is grey rock with the light going
        // out of its cracks, readable across a lane without a floating number.
        float vein = pylon_vein(lp * 2.0, seed);
        float heat = 0.22 + 0.78 * mhp;
        // A pulse the wave shares: they arrive together and they flicker together.
        heat *= 0.86 + 0.14 * sin(WORLD_T * 2.4 + minion_fx[mn_idx].w * 6.283);
        emissive += tint * (0.10 + 1.30 * vein) * heat;
        // Lit from inside the head, so the thing has a direction even in the dark.
        if (mn_part > 0.5) emissive += tint * (0.55 + 0.45 * heat);
        spec_pow = 18.0;
        spec_amt = 0.08;
    } else if (mat == MAT_WISP) {
        // Motes: sparks of the team's light orbiting the robe
        vec3 tint = team_tint(wisp_team);
        vec3 core = team_core(wisp_team);
        float pulse = 0.62 + 0.38 * sin(WORLD_T * (3.1 + 6.0 * (1.0 - wisp_hp)));
        emissive = mix(core, tint, 0.18) * (1.15 + 0.55 * pulse) * (0.55 + 0.45 * wisp_hp);
        albedo = vec3(0.0);
    } else if (mat == MAT_PROJ) {
        vec3 tint = spell_tint(proj_type);
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
        float fres = pow(1.0 - ndv, 2.0);
        emissive = tint * (1.1 + 0.9 * fres) + vec3(1.0) * pow(ndv, 8.0) * 0.8;
        if (proj_type > 3.5) {
            // frost: crystalline facets
            emissive *= 0.8 + 0.3 * abs(sin(hp.x * 40.0 + hp.z * 33.0));
        }
        albedo = vec3(0.0);
    } else if (mat == MAT_CAST_ORB) {
        // The orb burns in the spell's own colour and goes white-hot at the
        // top of the wind-up: the last tell before the release.
        vec3 tint = spell_tint(cast_code);
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
        float fres = pow(1.0 - ndv, 2.0);
        float hot = smoothstep(0.65, 1.0, cast_charge);
        emissive = mix(tint, vec3(1.0), hot * 0.55) * (0.85 + 1.5 * cast_charge + 1.1 * fres);
        emissive += vec3(1.0) * pow(ndv, 8.0) * (0.5 + 1.1 * hot);
        albedo = vec3(0.0);
    } else if (mat == MAT_HAND) {
        vec3 tint = hand_tint();
        vec3 core = hand_core();
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
        float fres = pow(1.0 - ndv, 2.0);
        emissive = mix(core, tint, 0.5 + 0.5 * fres) * (0.9 + 1.6 * fx.w + 0.5 * hand_cast.y) + core * pow(ndv, 6.0) * 0.6;
        albedo = vec3(0.0);
    } else if (mat == MAT_PICK) {
        // Light given a shape, in the team's colour like the hand that holds
        // it: a dim banded handle and a head that goes white where it bites.
        float team = pick_b[pk_idx].w;
        float heat = pick_c[pk_idx].w;
        vec3 tint = team_tint(team);
        vec3 core = team_core(team);
        float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
        float fres = pow(1.0 - ndv, 2.0);
        if (pk_part > 0.5) {
            emissive = mix(core, vec3(1.0), 0.15 + 0.6 * heat) * (1.2 + 2.2 * heat) + tint * fres * 0.9;
        } else {
            vec3 wr = pick_a[pk_idx].xyz;
            vec3 axis = pick_b[pk_idx].xyz - wr;
            float along = dot(hp - wr, axis) / max(dot(axis, axis), 1e-6);
            float band = 0.7 + 0.3 * sin(along * 38.0 - WORLD_T * 4.0);
            emissive = mix(tint, core, 0.25) * (0.45 + 0.45 * fres) * band;
        }
        albedo = vec3(0.0);
    } else if (mat == MAT_ROBE) {
        vec4 w = wisps[robe_idx];
        float team = floor(w.w);
        float whp = fract(w.w);
        vec3 tint = team_tint(team);
        vec3 core = team_core(team);
        float pulse = 0.62 + 0.38 * sin(WORLD_T * (3.1 + 6.0 * (1.0 - whp)));
        // Heavy matte cloth, dyed in the team's hue. Folds and thread are
        // painted on after the hit.
        vec3 dye = mix(tint, vec3(0.26, 0.24, 0.34), 0.50);
        vec3 cloth = dye * 0.32;
        float detail = robe_detail(hp);
        float trim = 0.9 + 0.3 * sin(WORLD_T * 2.6 + float(robe_idx));

        if (robe_part > 1.5) {
            // The face: light in the dark, a little brighter as it pulses
            emissive = (core * (2.0 + 0.5 * pulse) + tint * 0.6) * robe_aux * (0.6 + 0.4 * whp);
            albedo = vec3(0.0);
        } else if (robe_part > 0.5) {
            // The hood: the same cloth, gathered off the peak. The gathers tilt
            // the normal only — the ellipsoid is still the surface the ray hit.
            // Inside, the lining is lit by the face and brightens toward it,
            // with the team's trim stitched around the opening.
            float yaw = robes[robe_idx].w;
            vec3 fwd = vec3(cos(yaw), sin(yaw), 0.0);
            vec3 local = to_body(hp - w.xyz, fwd);
            float ang = atan(local.y, local.x);
            float gather = cos(ang * 5.0 - local.z * 3.0);
            vec3 crease = cross(hit_n, local);
            hit_n = normalize(hit_n + crease * (gather * 0.22 * inversesqrt(max(dot(crease, crease), 1e-8))));
            float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
            float fres = pow(1.0 - ndv, 3.0);
            float crest = gather * 0.5 + 0.5;
            vec3 outer = cloth * robe_weave(ang * 16.0, local.z * 48.0 + ang, detail);
            outer *= mix(0.62, 1.0, smoothstep(0.0, 0.85, crest));
            // The cowl's back sits in its own shadow.
            outer *= 1.0 - smoothstep(0.15, -0.40, local.x) * 0.16;
            float scale = 0.82 + 0.18 * whp;
            float near_face = smoothstep(0.50, 0.06, length(local.yz - FACE_CENTER.yz * scale));
            vec3 lining = mix(cloth * 0.40, tint * 0.16, 0.70);
            albedo = mix(outer, lining, backface);
            albedo += dye * pow(1.0 - ndv, 2.4) * 0.05 * (1.0 - backface);
            emissive = mix(tint, core, 0.45) * (0.025 * fres + backface * (0.06 + 0.16 * near_face));
            float rim = smoothstep(HOOD_OPEN_COS - 0.12, HOOD_OPEN_COS - 0.02, robe_aux);
            emissive += tint * rim * trim;
            emissive += core * rim * robe_stitches(ang * 11.0) * detail * 0.50;
            albedo *= 1.0 - rim * 0.28 * (1.0 - backface);
            spec_pow = 6.0;
            spec_amt = 0.02 * (1.0 - backface);
        } else {
            // Pleats: the surface was displaced by amp * sin(phase) radially, so
            // the normal tilts around the body by the derivative, -amp * N *
            // cos(phase). The tilt is steeper than the cloth actually moved, the
            // way a normal map is, and a finer crease joins it up close. The
            // shadow sits in the valleys of that tilt — with the ridges, not
            // shifted off them.
            float f = robe_aux;
            float yaw = robes[robe_idx].w;
            float hem_yaw = robe_waists[robe_idx].w;
            vec3 fwd = vec3(cos(yaw), sin(yaw), 0.0);
            vec3 sp = robe_space(hp, w.xyz, fwd);
            float around = atan(sp.y - w.y, sp.x - w.x);
            float phase = (around - mix(yaw, hem_yaw, f)) * ROBE_PLEATS;
            float ridge = cos(phase);
            float crest = ridge * 0.5 + 0.5;
            vec3 tangent = cross(vec3(0.0, 0.0, 1.0), hit_n);
            tangent *= inversesqrt(max(dot(tangent, tangent), 1e-6));
            float micro = cos(phase * 2.0 + f * 8.0);
            float tilt = ridge * robe_pleat_amp(f, robe_fx[robe_idx].x) * ROBE_PLEATS * 1.55;
            tilt = (tilt + micro * 0.055 * detail) * mix(1.0, 0.35, backface);
            hit_n = normalize(hit_n - tangent * tilt);
            float ndv = clamp(dot(hit_n, -rd), 0.0, 1.0);
            float fres = pow(1.0 - ndv, 3.0);

            vec3 outer = mix(cloth, tint * 0.40, crest * crest * 0.40);
            outer *= mix(vec3(0.78, 0.82, 0.96), vec3(1.04, 1.01, 0.98), smoothstep(0.10, 0.85, crest));
            outer *= mix(0.52, 1.0, smoothstep(0.0, 0.80, crest));
            outer *= robe_weave(around * 22.0, f * 52.0 + around, detail);
            // The front overlaps itself: a tuck of shadow, and one thread of
            // the team's light in the seam. The hood lays a soft dark on the chest.
            float from_front = abs(mod(around - yaw + 3.14159265, 6.28318530) - 3.14159265);
            float tuck = smoothstep(0.22, 0.02, from_front);
            float chest = smoothstep(0.30, 0.0, f) * smoothstep(1.0, 0.25, from_front);
            outer *= 1.0 - tuck * 0.30;
            outer *= 1.0 - chest * 0.20;
            // A bound hem under the embroidery, so the glow sits on an edge.
            outer *= 1.0 - smoothstep(0.84, 0.98, f) * 0.22;
            vec3 lining = mix(cloth * 0.38, tint * 0.15, 0.65);
            albedo = mix(outer, lining, backface);
            // Velvet: the nap brightens as the cloth turns away, broad and soft.
            albedo += dye * pow(1.0 - ndv, 2.4) * 0.05 * (1.0 - backface);

            // The light inside reaches the lining, brightest up near the face;
            // the outside only catches the faintest rim of it.
            emissive = mix(tint, core, 0.45) * (0.028 * fres + backface * (0.38 - 0.26 * f));
            // Silk along the pleats, and only where the moon rakes a ridge.
            vec3 thread = cross(hit_n, tangent);
            float th = dot(thread, normalize(-rd + MOON_DIR));
            float sheen = pow(max(1.0 - th * th, 0.0), 8.0);
            emissive += vec3(0.58, 0.60, 0.72) * sheen * crest * 0.08 * (1.0 - backface);
            // An embroidered seam follows the fluttering hem and reads as the
            // team's colour from across a lane. Up close it breaks into stitches.
            float seam = smoothstep(0.90, 0.975, f);
            emissive += tint * seam * trim;
            emissive += core * seam * robe_stitches(around * 16.0 - hem_yaw) * detail * 0.55;
            // The lapel thread, and the yoke where the hood is sewn on.
            float lapel = smoothstep(0.05, 0.012, abs(from_front - 0.10));
            emissive += tint * lapel * detail * 0.70;
            float yoke = smoothstep(0.025, 0.0, abs(f - 0.07));
            emissive += tint * yoke * detail * 0.55;
            spec_pow = 6.0;
            spec_amt = (0.014 + 0.022 * crest) * (1.0 - backface);
        }
        // Cloth, hood and face all glow harder as a dying wisp fills, so what
        // bursts reads as the light that was inside it all along.
        emissive += tint * death_glow(robe_fx[robe_idx].y);
        // A loaded haul tints the cloth the colour of the rock so you can
        // see who is walking a bag home from a lane away.
        float haul = robe_fx[robe_idx].z;
        if (haul > 0.02) {
            emissive += ore_tint(robe_fx[robe_idx].w) * haul * 0.40;
        }
    }

    vec3 color = emissive;
    if (albedo.r + albedo.g + albedo.b > 0.0) {
        // Ambient (cool sky bounce), moon key light, and all the point lights
        float up = 0.5 + 0.5 * hit_n.z;
        vec3 ambient = vec3(0.30, 0.31, 0.42) * (0.55 + 0.45 * up);
        color += albedo * ambient;
        float moon = max(dot(hit_n, MOON_DIR), 0.0);
        color += albedo * vec3(0.80, 0.82, 1.00) * moon * 1.15;
        vec3 view = -rd;
        vec3 hvec = normalize(view + MOON_DIR);
        color += vec3(0.6, 0.62, 0.75) * pow(max(dot(hit_n, hvec), 0.0), max(spec_pow, 1.0)) * spec_amt * moon;

        for (uint m = marked(lights_here, TILE_WISP_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            vec4 w = wisps[i];
            if (w.w < 0.5) continue;
            float team = floor(w.w);
            float hpv = fract(w.w);
            // A dying wisp lights the stone harder as it fills and flares as it
            // bursts, so the burst is on the ground as well as in the air.
            float lit = death_light(robe_fx[i].y);
            color += albedo * point_light(hp, hit_n, wisp_glow_center(w), team_tint(team), (2.4 + 1.2 * hpv) * lit, 10.0);
        }
        // A charging orb lights its own robe and the stone under it, so the
        // caster is lit by the spell they are about to throw.
        for (uint m = marked(lights_here, TILE_CAST_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            vec4 cs = wisp_cast[i];
            if (cs.w < 0.5) continue;
            color += albedo * point_light(hp, hit_n, cs.xyz, spell_tint(cs.w), 0.8 + 3.2 * wisp_aim[i].w, 8.0);
        }
        // A standing pylon is the main light in its lane, from about mid-shaft,
        // and it dims as mass comes off -- so a lane whose tower is being
        // ground down genuinely goes dark before the last node dies.
        for (uint m = marked(lights_here, TILE_PYLON_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            float standing = pylon_bound[i].w;
            if (standing <= 0.002) continue;
            vec3 c = pylons[i].xyz + vec3(0.0, 0.0, pylon_shape[i].x * 0.5);
            color += albedo * point_light(hp, hit_n, c, ore_tint(pylon_glow_ore(i)), 9.0 * standing, 22.0);
        }
        for (uint m = marked(lights_here, TILE_CRUSHER_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            float spin = crusher_fx[i].x;
            if (spin < 0.05 || crusher_fx[i].w < 0.0) continue;
            float flick = 0.75 + 0.25 * sin(WORLD_T * 41.0 + float(i)) * sin(WORLD_T * 27.0);
            color += albedo * point_light(hp, hit_n, crusher_nip(i), ore_tint(crusher_fx[i].w), 4.5 * spin * flick, 7.0);
        }
        for (uint m = marked(lights_here, TILE_PROJ_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            vec4 p = projectiles[i];
            if (p.w < 0.5) continue;
            color += albedo * point_light(hp, hit_n, p.xyz, spell_tint(floor(p.w)), 2.2, 7.0);
        }
        for (uint m = marked(lights_here, TILE_IMPACT_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            vec4 im = impacts[i];
            if (im.w < 0.5) continue;
            float age = fract(im.w);
            color += albedo * point_light(hp, hit_n, im.xyz, spell_tint(floor(im.w)), 9.0 * age * age, 9.0);
        }
        if (marked(lights_here, TILE_HAND_LIGHT) != 0u) {
            color += albedo * point_light(hp, hit_n, hand_pos.xyz, hand_tint(), 0.9 + 1.4 * fx.w + 0.6 * hand_cast.y, 6.0);
        }
        // The bite lights the rock it lands on.
        for (uint m = marked(lights_here, TILE_PICK_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            float heat = pick_c[i].w;
            if (pick_a[i].w < 0.01 || heat < 0.05) continue;
            vec3 head = pick_b[i].xyz + pick_c[i].xyz * (0.12 * pick_a[i].w);
            color += albedo * point_light(hp, hit_n, head, team_core(pick_b[i].w), 3.0 * heat, 4.0);
        }
        for (uint m = marked(lights_here, TILE_BEAM_LIGHTS); m != 0u; m &= m - 1u) {
            int i = findLSB(int(m));
            float code = beams[i].w;
            if (code < 0.5) continue;
            float flicker = 0.85 + 0.15 * sin(WORLD_T * 53.0 + float(i) * 1.3);
            color += albedo * point_light(hp, hit_n, beam_ends[i].xyz, spell_tint(code), 6.0 * flicker, 8.0);
        }
    }

    // Distance fog toward the horizon color
    float fog = 1.0 - exp(-hit_t * 0.0066);
    if (mat == MAT_WISP || mat == MAT_PROJ || mat == MAT_HAND || mat == MAT_PICK || mat == MAT_ROBE || mat == MAT_CAST_ORB) fog *= 0.5;
    color = mix(color, sky_here * 1.15, fog);
    color += aura;

    // Tonemap
    color = 1.0 - exp(-color * 1.5);

    // Screen-space effects. The un-normalized ray length grows toward the
    // screen edges, which gives a cheap radial factor.
    float edge = clamp((length(ray_dir) - 1.0) * 1.6, 0.0, 1.0);
    color *= 1.0 - 0.28 * edge * edge;
    // Hurt: red bleed from the edges
    color = mix(color, vec3(0.75, 0.05, 0.02), fx.x * (0.25 + 0.75 * edge) * 0.8);
    // Mend: the hurt vignette run backwards -- verdant, brightest at the
    // centre, and it lifts the image instead of staining it.
    color = mix(color, vec3(0.25, 0.85, 0.45), fx2.w * (0.85 - 0.55 * edge) * 0.22);
    // Blink / cast flash
    color = mix(color, team_core(fx.z), fx.y * 0.55);
    // Dead: desaturate
    if (fx2.y > 0.5) {
        float l = dot(color, vec3(0.3, 0.59, 0.11));
        color = mix(color, vec3(l) * 0.7, 0.75);
    }
    frag_color = vec4(clamp(color, 0.0, 1.0), 1.0);
}
