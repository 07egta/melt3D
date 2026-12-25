// Metal source, compiled when the renderer starts.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float4x4 viewProj, invViewProj, lightViewProj;
    float4 eye, skyTop, skyBottom, backdrop;
    float4 ld0, lc0, ld1, lc1, ld2, lc2;
    float4 params, view, center;
};
struct V { float4 p; float4 n; float4 c; float4 e; };

static float3 lin(float3 c) { return pow(max(c, 0.0), float3(2.2)); }
static float3 srgb(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }
// keeps mid tones, rolls off the highlights
static float3 tone(float3 c) {
    float3 s = 0.72 + 0.28 * (1.0 - exp(-(c - 0.72) / 0.28));
    return select(c, s, c > 0.72);
}

static bool bright(float3 c) { return dot(c, float3(0.3, 0.6, 0.1)) > 0.5; }

struct Full { float4 pos [[position]]; float2 uv; };
vertex Full full_v(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    Full o; o.pos = float4(p * 2.0 - 1.0, 1.0, 1.0); o.uv = p; return o;
}
// `uv`: 0...1 over the picture, up is up
static float3 studio(constant U& u, float2 uv) {
    float3 base = u.backdrop.rgb;
    // a studio sweep: brightest where the floor turns into the wall
    float3 c = mix(base * 0.955, bright(base) ? mix(base, u.skyTop.rgb, 0.4) : base * 1.2, smoothstep(0.0, 0.9, uv.y));
    c += 0.05 * exp(-6.0 * pow(uv.y - 0.62, 2.0) - 2.0 * pow(uv.x - 0.5, 2.0));
    return c * (1.0 - 0.10 * dot(uv - 0.5, uv - 0.5));
}
fragment float4 backdrop_f(Full in [[stage_in]], constant U& u [[buffer(1)]]) {
    float3 c = studio(u, in.uv);
    // a trace of noise, or the wide gradient shows steps
    float grain = fract(sin(dot(in.pos.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5;
    return float4(min(c, 1.0) + grain / 255.0, 1.0);
}

// `at`: the pixel. The samples are turned a little differently at each one, so the soft edge has no steps.
static float shadowAt(depth2d<float> map, constant U& u, float3 p, float spread, float bias, float2 at) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float4 q = u.lightViewProj * float4(p, 1.0);
    float2 uv = float2(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5);
    if (any(uv < 0.0) || any(uv > 1.0)) return 1.0;
    float sum = 0.0, turn = 6.28318 * fract(52.9829189 * fract(dot(at, float2(0.06711056, 0.00583715))));
    for (int i = 0; i < 40; i++) {
        float r = sqrt((i + 0.5) / 40.0), a = i * 2.39996 + turn;
        sum += map.sample_compare(s, uv + float2(cos(a), sin(a)) * r * spread, q.z - bias);
    }
    return sum / 40.0;
}

struct M { float4 pos [[position]]; float3 world; float3 n; float3 color; float rough; float metal; float sel; float open; };
vertex M mesh_v(uint i [[vertex_id]], const device V* v [[buffer(0)]], constant U& u [[buffer(1)]], const device float* flags [[buffer(2)]]) {
    M o;
    o.world = v[i].p.xyz;
    o.pos = u.viewProj * float4(o.world, 1.0);
    o.n = v[i].n.xyz; o.rough = v[i].n.w;
    o.color = v[i].c.xyz; o.metal = v[i].c.w;
    int owner = int(v[i].p.w);
    o.sel = owner >= 0 ? flags[owner] : 0.0;
    o.open = v[i].e.w;
    return o;
}
struct OL { float4 pos [[position]]; float sel; };
vertex OL outline_v(uint i [[vertex_id]], const device V* v [[buffer(0)]], constant U& u [[buffer(1)]], const device float* flags [[buffer(2)]]) {
    OL o;
    // a little farther away than it is, or folds of the rim show through the front as specks
    float3 at = v[i].p.xyz;
    float4 p = u.viewProj * float4(at + (at - u.eye.xyz) * 0.012, 1.0);
    float2 n = (u.viewProj * float4(v[i].e.xyz, 0.0)).xy * u.view.xy;
    p.xy += n / max(length(n), 1e-6) * 2.6 * 2.0 / u.view.xy * p.w;
    o.pos = p;
    int owner = int(v[i].p.w);
    o.sel = owner >= 0 ? flags[owner] : 0.0;
    return o;
}
fragment float4 outline_f(OL in [[stage_in]]) {
    if (in.sel < 0.25) discard_fragment();
    return in.sel < 0.75 ? float4(1.0, 0.70, 0.42, 1.0) : float4(0.97, 0.34, 0.18, 1.0);
}
fragment float4 mesh_f(M in [[stage_in]], constant U& u [[buffer(1)]], depth2d<float> map [[texture(0)]]) {
    float3 n = normalize(in.n), view = normalize(u.eye.xyz - in.world);
    if (dot(n, view) < -0.2) n = -n;
    float3 base = lin(in.color);
    float up = n.z * 0.5 + 0.5;
    float3 amb = mix(lin(u.skyBottom.rgb), lin(u.skyTop.rgb), up) * u.params.y * 0.70 + 0.05;
    // a little darker close to the floor, like a resting lump of clay
    amb *= mix(0.80, 1.0, smoothstep(-2.0, 14.0, in.world.z));
    // creases are darker, and keep the colour of the clay instead of going grey
    float open = mix(0.50, 1.0, smoothstep(0.0, 1.0, in.open));
    amb *= open;
    float3 light = amb;
    float3 spec = float3(0.0);
    float shin = mix(90.0, 8.0, clamp(in.rough, 0.0, 1.0));
    float shade = shadowAt(map, u, in.world + n * 0.6, 0.006, 0.004, in.pos.xy);
    float4 dirs[3] = { u.ld0, u.ld1, u.ld2 };
    float4 cols[3] = { u.lc0, u.lc1, u.lc2 };
    for (int i = 0; i < 3; i++) {
        float3 l = dirs[i].xyz;
        float power = cols[i].w;
        if (power <= 0.0) continue;
        float wrap = saturate((dot(n, l) + 0.35) / 1.35);
        float s = i == 0 ? mix(1.0, shade, 0.45 * u.params.z) : 1.0;
        light += lin(cols[i].rgb) * power * wrap * s * 0.92 * mix(1.0, open, 0.5);
        float3 h = normalize(l + view);
        spec += lin(cols[i].rgb) * power * pow(saturate(dot(n, h)), shin) * (1.0 - in.rough) * 0.45 * s;
    }
    float gloss = 1.0 - clamp(in.rough, 0.0, 1.0), nv = saturate(dot(n, view));
    // what a big soft lamp overhead and the room around would mirror in the surface
    float3 r = reflect(-view, n);
    float lamp = smoothstep(0.35, 0.95, dot(r, normalize(float3(-0.35, -0.55, 1.0))));
    float3 room = mix(lin(u.skyBottom.rgb), lin(u.skyTop.rgb), smoothstep(-0.4, 0.5, r.z)) * u.params.y + lamp * 0.9;
    float fres = 0.04 + 0.96 * pow(1.0 - nv, 5.0);
    float3 mirror = mix(float3(fres), max(base, float3(fres)), in.metal);
    float3 c = base * (light + base * 0.10 * open) * (1.0 - in.metal * 0.6) + spec * mix(float3(0.55), base * 2.0, in.metal)
             + room * mirror * gloss * (0.35 + 0.65 * gloss) * open;
    c = srgb(tone(c * u.params.x));
    if (in.sel > 0.01) {
        c = mix(c, float3(1.0, 0.86, 0.80), saturate(in.sel) * (0.05 + 0.22 * pow(1.0 - nv, 2.5)));
    }
    // the floor covers what has sunk into it, all but a trace that tells it is still there
    if (u.skyTop.w > 0.5 && in.world.z < 0.0) {
        float4 q = u.viewProj * float4(in.world, 1.0);
        c = mix(c, min(studio(u, q.xy / q.w * 0.5 + 0.5), 1.0), 0.86);
    }
    return float4(c, 1.0);
}

struct S { float4 pos [[position]]; };
vertex S shadow_v(uint i [[vertex_id]], const device V* v [[buffer(0)]], constant U& u [[buffer(1)]]) {
    S o; o.pos = u.lightViewProj * float4(v[i].p.xyz, 1.0); return o;
}

struct G { float4 pos [[position]]; float3 world; };
vertex G ground_v(uint i [[vertex_id]], constant U& u [[buffer(1)]]) {
    float2 q[6] = { {-1,-1}, {1,-1}, {1,1}, {-1,-1}, {1,1}, {-1,1} };
    G o; o.world = float3(u.center.xy + q[i] * u.view.z, -0.02); o.pos = u.viewProj * float4(o.world, 1.0); return o;
}
static float gridLine(float2 p, float step) {
    float2 q = p / step;
    float2 w = fwidth(q);
    float2 g = abs(fract(q - 0.5) - 0.5) / max(w, 1e-5);
    float a = 1.0 - saturate(min(g.x, g.y));
    return a * saturate(1.5 - max(w.x, w.y) * 4.0);
}
fragment float4 ground_f(G in [[stage_in]], constant U& u [[buffer(1)]], depth2d<float> map [[texture(0)]]) {
    float fade = 1.0 - smoothstep(0.35, 1.0, length(in.world.xy - u.center.xy) / u.view.z);
    bool light = bright(u.backdrop.rgb);
    float3 dark = light ? float3(0.13, 0.11, 0.22) : u.backdrop.rgb * 0.25;
    float sh = 0.0;
    if (u.view.w > 0.5) sh = (1.0 - shadowAt(map, u, in.world, 0.030, 0.002, in.pos.xy)) * (light ? 0.40 : 0.65) * u.params.z;
    float grid = 0.0;
    if (u.params.w > 0.5) grid = max(gridLine(in.world.xy, 10.0) * 0.07, gridLine(in.world.xy, 50.0) * 0.15);
    float3 line = light ? float3(0.22, 0.20, 0.34) : float3(0.85);
    float a = (sh + grid * (1.0 - sh)) * fade;
    float3 c = a > 0.0 ? (dark * sh + line * grid * (1.0 - sh)) / max(sh + grid * (1.0 - sh), 1e-4) : line;
    return float4(c, a);
}

struct OV { float2 pos; float2 pad; float4 color; };
struct O { float4 pos [[position]]; float4 color; };
vertex O overlay_v(uint i [[vertex_id]], const device OV* v [[buffer(0)]], constant U& u [[buffer(1)]]) {
    O o;
    o.pos = float4(v[i].pos.x / u.view.x * 2.0 - 1.0, 1.0 - v[i].pos.y / u.view.y * 2.0, 0.0, 1.0);
    o.color = v[i].color;
    return o;
}
fragment float4 overlay_f(O in [[stage_in]]) { return in.color; }
"""
