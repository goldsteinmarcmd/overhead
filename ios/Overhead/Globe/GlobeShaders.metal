#include <metal_stdlib>
using namespace metal;

// World space is Earth-fixed: x through 0°N 0°E, z through the north pole, Earth radius 1.

struct Uniforms {
    float4x4 viewProjection;
    float4x4 inverseViewProjection;
    float3 eye;
    float3 sun;
    float2 viewport;      // pixels
    float pixelScale;     // pixels per point
    float secondsAhead;   // since the snapshot in the position buffer
    float satelliteScale; // pixels across, per Earth radius of size, at distance 1
};

constant float kmToWorld = 1.0 / 6371.0;

// ------------------------------------------------------------------ backdrop

struct SkyOut {
    float4 position [[position]];
    float2 ndc;
};

vertex SkyOut skyVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2) * 2.0 - 1.0;
    return { float4(p, 1.0, 1.0), p };
}

/// Atmosphere: a glow that falls off with how far each sight line passes from Earth.
fragment float4 skyFragment(SkyOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float4 far = u.inverseViewProjection * float4(in.ndc, 1.0, 1.0);
    float3 dir = normalize(far.xyz / far.w - u.eye);
    float along = -dot(u.eye, dir);
    float3 nearest = u.eye + dir * along;
    float miss = length(nearest);
    float3 base = mix(float3(0.0016, 0.0026, 0.0052), float3(0.0035, 0.0072, 0.016), saturate(0.5 - in.ndc.y * 0.35));
    if (along <= 0.0) return float4(base, 1.0);
    float glow = exp(-max(miss - 1.0, 0.0) * 26.0);
    float day = smoothstep(-0.35, 0.55, dot(nearest / max(miss, 1e-4), u.sun));
    return float4(base + float3(0.10, 0.36, 0.62) * glow * (0.10 + 0.75 * day), 1.0);
}

// --------------------------------------------------------------------- Earth

struct EarthOut {
    float4 position [[position]];
    float3 normal;
    float2 uv;
};

vertex EarthOut earthVertex(uint id [[vertex_id]],
                            const device packed_float2 *grid [[buffer(1)]],
                            constant Uniforms &u [[buffer(0)]]) {
    float2 uv = grid[id];
    float lon = (uv.x - 0.5) * 2.0 * M_PI_F;
    float lat = (0.5 - uv.y) * M_PI_F;
    float3 n = float3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat));
    return { u.viewProjection * float4(n, 1.0), n, uv };
}

fragment float4 earthFragment(EarthOut in [[stage_in]],
                              constant Uniforms &u [[buffer(0)]],
                              texture2d<float> day [[texture(0)]],
                              texture2d<float> night [[texture(1)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 n = normalize(in.normal);
    float3 toEye = normalize(u.eye - n);
    float sun = dot(n, u.sun);
    float lit = smoothstep(-0.10, 0.30, sun);

    float3 ground = day.sample(s, in.uv).rgb;
    float3 lights = night.sample(s, in.uv).rgb;
    float3 color = ground * (0.035 + 1.15 * lit * (0.35 + 0.65 * saturate(sun)));
    color += lights * float3(1.0, 0.80, 0.52) * (1.0 - smoothstep(-0.16, 0.06, sun)) * 0.95;

    float rim = pow(1.0 - saturate(dot(n, toEye)), 3.2);
    color += float3(0.12, 0.40, 0.66) * rim * (0.10 + 0.85 * lit);
    return float4(color, 1.0);
}

// ---------------------------------------------------------------- satellites

struct SatelliteStyle {
    uchar4 color;   // linear RGB; alpha 0 hides it
    float size;     // across, in Earth radii; 0 when unknown
};

struct DiscOut {
    float4 position [[position]];
    float4 color;
    float2 offset;  // pixels from the middle
    float radius;   // pixels
};

/// Each instance is one satellite: a disc as wide as the satellite really is. Not a Metal
/// point, because those cannot be narrower than a pixel or wider than 511.
vertex DiscOut satelliteVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                               constant Uniforms &u [[buffer(0)]],
                               const device float3 *positions [[buffer(1)]],
                               const device float3 *velocities [[buffer(2)]],
                               const device SatelliteStyle *styles [[buffer(3)]]) {
    const DiscOut hidden = { float4(0, 0, -2, 1), float4(0), float2(0), 0 };
    SatelliteStyle style = styles[id];
    float3 km = positions[id];
    // Decayed orbits arrive as the origin: fast math makes isnan() unreliable.
    if (style.color.a == 0 || dot(km, km) < 1.0) return hidden;
    float3 world = (km + velocities[id] * u.secondsAhead) * kmToWorld;
    float4 center = u.viewProjection * float4(world, 1.0);
    if (center.w <= 0.0) return hidden;
    float across = style.size * u.satelliteScale / center.w;
    // Narrower than a pixel is too small to see, so it is not drawn. Same rule in GlobeCamera.pixelsAcross.
    if (across < 1.0) return hidden;
    float radius = across * 0.5;
    float2 offset = (float2(corner & 1, corner >> 1) * 2.0 - 1.0) * (radius + 1.0);   // room for the soft edge
    center.xy += offset * 2.0 / u.viewport * center.w;
    return { center, float4(style.color) / 255.0, offset, radius };
}

fragment float4 satelliteFragment(DiscOut in [[stage_in]]) {
    float cover = saturate(in.radius - length(in.offset) + 0.5);
    if (cover <= 0.0) discard_fragment();
    return float4(in.color.rgb, in.color.a * cover);
}

// ------------------------------------------------------------------- markers

struct Marker {
    float3 position;   // world
    float4 color;
    float size;        // points across
    float ring;        // line width in points; 0 draws a filled dot
};

struct MarkerOut {
    float4 position [[position]];
    float size [[point_size]];
    float4 color;
    float pixels;
    float ring;
};

vertex MarkerOut markerVertex(uint id [[vertex_id]],
                              constant Uniforms &u [[buffer(0)]],
                              constant Marker *markers [[buffer(1)]]) {
    Marker m = markers[id];
    float pixels = m.size * u.pixelScale;
    return { u.viewProjection * float4(m.position, 1.0), pixels, m.color, pixels, m.ring * u.pixelScale };
}

fragment float4 markerFragment(MarkerOut in [[stage_in]], float2 p [[point_coord]]) {
    float r = length(p - 0.5) * in.pixels;       // pixels from the middle
    float outer = in.pixels * 0.5 - 1.0;
    float a = saturate(outer - r + 0.5);
    if (in.ring > 0.0) a *= saturate(r - (outer - in.ring) + 0.5);
    if (a <= 0.0) discard_fragment();
    return float4(in.color.rgb, in.color.a * a);
}

// --------------------------------------------------------------------- lines

struct LineStyle {
    float4 color;
    float width;       // points
    float rotation;    // turns inertial points into the Earth-fixed frame, radians
};

struct LineOut {
    float4 position [[position]];
    float4 color;
};

/// Each instance is one segment, widened to a quad on screen.
vertex LineOut lineVertex(uint id [[vertex_id]], uint segment [[instance_id]],
                          constant Uniforms &u [[buffer(0)]],
                          const device float3 *points [[buffer(1)]],
                          constant LineStyle &style [[buffer(2)]],
                          constant uint &stride [[buffer(3)]]) {
    float c = cos(style.rotation), s = sin(style.rotation);
    float3 pa = points[segment * stride], pb = points[segment * stride + 1];
    pa = float3(c * pa.x + s * pa.y, -s * pa.x + c * pa.y, pa.z);
    pb = float3(c * pb.x + s * pb.y, -s * pb.x + c * pb.y, pb.z);
    float4 a = u.viewProjection * float4(pa, 1.0);
    float4 b = u.viewProjection * float4(pb, 1.0);
    if (a.w <= 0.01 || b.w <= 0.01) return { float4(0, 0, -2, 1), float4(0) };
    float2 along = (b.xy / b.w - a.xy / a.w) * u.viewport;
    float len = length(along);
    float2 side = len > 1e-4 ? float2(-along.y, along.x) / len : float2(0, 1);
    float4 p = (id & 2) ? b : a;
    float sign = (id & 1) ? 1.0 : -1.0;
    p.xy += side * sign * style.width * u.pixelScale / u.viewport * p.w;
    return { p, style.color };
}

fragment float4 lineFragment(LineOut in [[stage_in]]) {
    return in.color;
}
