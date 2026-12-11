// Value noise shared by everything made of ore: the tower bake
// (tower_bake.comp) displaces the rock with it and the scene shader
// (../scene.glsl) grains and veins the same rock, the chunks and the minions
// with it, so a lump you can see is a lump in the shape.

uint pylon_uhash(int x, int y, int z) {
    uint n = uint(x) * 1597334677u ^ uint(y) * 3812015801u ^ uint(z) * 3299493293u;
    n = (n << 13) ^ n;
    n = n * (n * n * 15731u + 789221u) + 1376312589u;
    return n;
}

float pylon_hash31(int x, int y, int z) {
    return float(pylon_uhash(x, y, z) & 0x7fffffffu) / 2147483647.0;
}

// x: the noise, 0..1. yzw: its gradient with respect to p. One set of eight
// hashes gives both, so a surface that wants a bump normal as well as a grain
// value pays for the lattice once.
vec4 pylon_vnoise_d(vec3 p) {
    vec3 ip = floor(p);
    int ix = int(ip.x);
    int iy = int(ip.y);
    int iz = int(ip.z);
    vec3 f = p - ip;
    vec3 u = f * f * (3.0 - 2.0 * f);
    vec3 du = 6.0 * f * (1.0 - f);
    float a = pylon_hash31(ix,     iy,     iz);
    float b = pylon_hash31(ix + 1, iy,     iz);
    float c = pylon_hash31(ix,     iy + 1, iz);
    float d = pylon_hash31(ix + 1, iy + 1, iz);
    float e = pylon_hash31(ix,     iy,     iz + 1);
    float g = pylon_hash31(ix + 1, iy,     iz + 1);
    float h = pylon_hash31(ix,     iy + 1, iz + 1);
    float k = pylon_hash31(ix + 1, iy + 1, iz + 1);
    float k1 = b - a;
    float k2 = c - a;
    float k3 = e - a;
    float k4 = a - b - c + d;
    float k5 = a - c - e + h;
    float k6 = a - b - e + g;
    float k7 = -a + b + c - d + e - g - h + k;
    float v = a + k1 * u.x + k2 * u.y + k3 * u.z
            + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x
            + k7 * u.x * u.y * u.z;
    vec3 grad = du * vec3(
        k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z,
        k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x,
        k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y);
    return vec4(v, grad);
}

float pylon_vnoise(vec3 p) {
    return pylon_vnoise_d(p).x;
}
