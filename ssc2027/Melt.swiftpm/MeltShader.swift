/// The GPU program, compiled when the app starts.
///
/// Every shape is a "signed distance": a function that says how far a point is
/// from the surface (negative inside, zero on the surface, positive outside).
let meltShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 resolution;
    float distance;
    float melt;
};

float sphere(float3 p, float radius) {
    return length(p) - radius;
}

// A ring facing the viewer. First measure how far p is from the circle that
// runs through the middle of the tube, then subtract the tube's thickness.
float ring(float3 p, float radius, float thickness) {
    float2 toCircle = float2(length(p.xy) - radius, p.z);
    return length(toCircle) - thickness;
}

// TASK 1: make the two shapes melt together.
// `a` and `b` are the distances to each shape. `k` is the melt amount.
// Plain min() keeps the nearest shape, so the seam is a sharp crease.
float meltTogether(float a, float b, float k) {
    return min(a, b);
}

float sceneDistance(float3 p, constant Uniforms &u) {
    float3 offset = float3(u.distance * 0.5, 0.0, 0.0);
    float left = sphere(p + offset, 0.8);
    float right = ring(p - offset, 0.58, 0.22);
    return meltTogether(left, right, u.melt);
}

// The direction the surface faces: how the distance changes along x, y and z.
float3 surfaceNormal(float3 p, constant Uniforms &u) {
    float2 e = float2(0.001, 0.0);
    return normalize(float3(
        sceneDistance(p + e.xyy, u) - sceneDistance(p - e.xyy, u),
        sceneDistance(p + e.yxy, u) - sceneDistance(p - e.yxy, u),
        sceneDistance(p + e.yyx, u) - sceneDistance(p - e.yyx, u)));
}

// One triangle that covers the whole screen.
vertex float4 fullScreen(uint id [[vertex_id]]) {
    float2 corner = float2((id << 1) & 2, id & 2);
    return float4(corner * 2.0 - 1.0, 0.0, 1.0);
}

fragment float4 drawScene(float4 position [[position]],
                          constant Uniforms &u [[buffer(0)]]) {
    float2 uv = (position.xy * 2.0 - u.resolution) / min(u.resolution.x, u.resolution.y);
    float3 origin = float3(0.0, 0.0, 5.0);
    float3 direction = normalize(float3(uv.x, -uv.y, -2.2));

    // Walk along the ray. The distance says how far it is safe to step.
    float travelled = 0.0;
    for (int i = 0; i < 96 && travelled < 10.0; i++) {
        float3 p = origin + direction * travelled;
        float d = sceneDistance(p, u);
        if (d < 0.001) {
            float light = max(dot(surfaceNormal(p, u), normalize(float3(0.5, 0.8, 0.6))), 0.0);
            return float4(float3(0.10, 0.65, 0.50) * (0.3 + 0.8 * light), 1.0);
        }
        travelled += d;
    }
    return float4(0.94, 0.95, 0.93, 1.0);
}
"""
