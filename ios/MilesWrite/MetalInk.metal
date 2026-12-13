#include <metal_stdlib>
using namespace metal;

struct InkPrimitive {
    float4 centerRadii;
    float4 pose;
    float4 ab;
    float4 cd;
};

struct InkVertex {
    float4 position [[position]];
    float2 point;
    uint index [[flat]];
    uint bridge [[flat]];
};

constant float2 corners[] = {
    float2(0, 0), float2(1, 0), float2(0, 1),
    float2(0, 1), float2(1, 0), float2(1, 1)
};

vertex InkVertex milesInkVertex(uint vertexID [[vertex_id]], uint index [[instance_id]],
                                const device InkPrimitive *stamps [[buffer(0)]],
                                constant float4 &viewport [[buffer(1)]],
                                constant float2 &metrics [[buffer(2)]]) {
    const InkPrimitive ink = stamps[index];
    const bool bridge = vertexID >= 6;
    const float pixel = metrics.y;
    float2 lo, hi;
    if (bridge) {
        lo = min(min(ink.ab.xy, ink.ab.zw), min(ink.cd.xy, ink.cd.zw)) - pixel;
        hi = max(max(ink.ab.xy, ink.ab.zw), max(ink.cd.xy, ink.cd.zw)) + pixel;
        if (ink.pose.z == 0) hi = lo; // First sample or a zero-length move.
    } else {
        const float2 radii = ink.centerRadii.zw;
        const float2 u = ink.pose.xy * radii.x;
        const float2 v = ink.pose.yx * radii.y;
        const float2 extent = sqrt(u * u + v * v) + pixel;
        lo = ink.centerRadii.xy - extent;
        hi = ink.centerRadii.xy + extent;
    }
    InkVertex out;
    out.point = mix(lo, hi, corners[vertexID % 6]);
    const float2 view = (out.point * metrics.x - viewport.xy) / viewport.zw;
    out.position = float4(2 * view.x - 1, 1 - 2 * view.y, 0, 1);
    out.index = index;
    out.bridge = bridge ? 1u : 0u;
    return out;
}

// Use a signed edge distance with nonzero winding. A pair of different tilted
// nibs may produce a concave bridge, so intersecting four half-planes is unsafe.
static inline float bridgeDistance(float2 p, InkPrimitive ink) {
    const float2 points[4] = { ink.ab.xy, ink.ab.zw, ink.cd.xy, ink.cd.zw };
    float closest = INFINITY;
    int winding = 0;
    for (uint i = 0; i < 4; ++i) {
        const float2 a = points[i];
        const float2 b = points[(i + 1) & 3];
        const float2 d = b - a;
        const float2 ap = p - a;
        const float t = saturate(dot(ap, d) / max(dot(d, d), 1e-12f));
        const float2 residual = ap - d * t;
        closest = min(closest, dot(residual, residual));
        const float side = d.x * ap.y - d.y * ap.x;
        if (a.y <= p.y && b.y > p.y && side > 0) ++winding;
        if (b.y <= p.y && a.y > p.y && side < 0) --winding;
    }
    return (winding == 0 ? 1.0f : -1.0f) * sqrt(closest);
}

fragment float4 milesInkFragment(InkVertex in [[stage_in]],
                                  const device InkPrimitive *stamps [[buffer(0)]],
                                  constant float4 &tint [[buffer(1)]]) {
    const InkPrimitive ink = stamps[in.index];
    float field;
    if (in.bridge != 0) {
        field = bridgeDistance(in.point, ink);
    } else {
        const float2 offset = in.point - ink.centerRadii.xy;
        const float2 u = ink.pose.xy;
        const float2 local = float2(dot(offset, u), dot(offset, float2(-u.y, u.x)));
        field = length(local / ink.centerRadii.zw) - 1;
    }
    const float coverage = saturate(0.5f - field / max(fwidth(field), 1e-6f));
    const float alpha = tint.a * coverage;
    return float4(tint.rgb * alpha, alpha);
}
