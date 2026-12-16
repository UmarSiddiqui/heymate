// HeyMate's 3D figure shader, compiled at run time by DaVinciMetalRenderer.swift.
// HeyMate/DaVinciShaders.txt is a byte-identical copy (the app bundles that one).
//
// Passes: part identifiers for opaque parts and for clear parts (single sample), the shaded colour (4x MSAA,
// premultiplied linear light plus a coverage channel), then a full-screen pass that draws the ink silhouette,
// seams between parts and cut edges, and encodes sRGB.
#include <metal_stdlib>
using namespace metal;

// ---- mate-shared-shading:begin ----
// Written in the subset that reads the same in MSL and GLSL; mate-stage3d.js carries it translated
// (float2/float3/float4 become vec2/vec3/vec4) for the browser path.
float3 mate_front(float3 toEye) {
    float3 flatView = float3(toEye.x, 0.0, toEye.z);
    float flatLength = length(flatView);
    return flatLength > 0.0001 ? flatView / flatLength : float3(0.0, 0.0, 1.0);
}
float3 mate_right(float3 front) {
    return normalize(float3(front.z, 0.0, -front.x));
}
float3 mate_key_light(float3 front, float3 right) {
    return normalize(right * -0.55 + float3(0.0, 0.9, 0.0) + front * 0.6);
}
float3 mate_rim_light(float3 front, float3 right) {
    return normalize(right * 0.5 + float3(0.0, 0.35, 0.0) - front * 0.95);
}
float3 mate_illustrated(float3 base, float3 N, float3 V, float3 L, float roughness, float metalness, float aa) {
    float ndl = dot(N, L);
    float lit = smoothstep(-0.06, 0.10, ndl);
    float3 cool = float3(0.80, 0.86, 1.08);
    float3 own = mix(base, base * cool, 0.35 * metalness);
    float3 shade = own * cool * 0.62;
    shade = mix(shade, shade * 0.80, 1.0 - smoothstep(-0.75, -0.15, ndl));
    float3 color = mix(shade, own * (0.94 + 0.06 * max(ndl, 0.0)), lit);
    float rim = pow(1.0 - clamp(dot(N, V), 0.0, 1.0), 3.0) * lit;
    color = color + (float3(1.0) - color) * 0.22 * rim;
    float3 H = normalize(L + V);
    float spread = mix(0.012, 0.16, clamp(roughness, 0.0, 1.0)) * (1.0 + metalness);
    float spot = smoothstep(1.0 - spread - aa, 1.0 - spread + aa, dot(N, H));
    float strength = mix(0.85, 0.2, clamp(roughness, 0.0, 1.0));
    return mix(color, float3(1.0), spot * strength * lit);
}
float3 mate_room(float3 dir, float roughness) {
    float soft = 0.06 + 0.5 * roughness;
    float3 room = mix(float3(0.10, 0.10, 0.11), float3(0.42, 0.44, 0.47), smoothstep(-0.3 - soft, soft, dir.y));
    room = mix(room, float3(0.86, 0.88, 0.91), smoothstep(0.4 - soft, 0.75 + soft, dir.y));
    float box = smoothstep(0.82 - soft, 0.88 + soft * 0.5, dot(dir, normalize(float3(-0.6, 0.55, 0.6))));
    float strip = (1.0 - smoothstep(0.05, 0.1 + soft, abs(dir.x - 0.85))) * smoothstep(-0.4, -0.1, dir.y);
    return room + float3(2.2, 2.2, 2.1) * box * (1.0 - roughness * 0.6) + float3(1.2, 1.25, 1.35) * strip * (1.0 - roughness * 0.5);
}
float3 mate_studio(float3 base, float3 N, float3 V, float3 L, float3 rimL, float3 front, float3 right, float roughness, float metalness) {
    float rough = clamp(roughness, 0.05, 1.0);
    float a2 = rough * rough * rough * rough;
    float ndl = max(dot(N, L), 0.0);
    float ndv = max(dot(N, V), 0.0001);
    float3 H = normalize(L + V);
    float ndh = max(dot(N, H), 0.0);
    float lobe = ndh * ndh * (a2 - 1.0) + 1.0;
    float d = a2 / (3.14159 * lobe * lobe);
    float3 f0 = mix(float3(0.04), base, metalness);
    float3 fresnel = f0 + (float3(1.0) - f0) * pow(1.0 - ndv, 5.0);
    float3 sky = mix(float3(0.30, 0.29, 0.28), float3(0.95, 0.97, 1.0), 0.5 + 0.5 * N.y);
    float3 diffuse = base * (1.0 - metalness) * (sky * 0.55 + float3(1.0, 0.97, 0.92) * ndl * 0.8);
    float3 R = reflect(-V, N);
    float3 env = mate_room(float3(dot(R, right), R.y, dot(R, front)), rough) * fresnel * mix(0.3, 1.0, metalness);
    float3 spec = float3(min(d, 40.0) * ndl * 0.12) * fresnel;
    float rim = pow(1.0 - ndv, 2.0) * max(dot(N, rimL), 0.0);
    float3 color = diffuse + env + spec + float3(0.55, 0.65, 0.85) * rim * 0.35;
    return color / (float3(1.0) + color * 0.18);
}
float3 mate_encode(float3 linearColor) {
    float3 x = clamp(linearColor, float3(0.0), float3(1.0));
    float3 low = x * 12.92;
    float3 high = 1.055 * pow(x, float3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(float3(0.0031308), x));
}
// ---- mate-shared-shading:end ----

struct DVVertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float2 uv;
    packed_float3 color;
    float unused;
};

struct DVFrame {
    float4x4 viewProjection;   // world to clip, Metal depth range
    float4 eye;                // camera position
    float4 front;              // camera's horizontal front (toward the viewer)
    float4 right;
    int4 style;                // x: illustrated
    float4 lines;              // x: ink width px, y: seam width px, z: seam strength
    float4 ink;                // linear ink colour
};

struct DVPart {
    float4x4 model;
    float4x4 normalMatrix;
    float4 color;              // rgb, opacity
    float4 emissive;
    float4 surface;            // roughness, metalness, opacity, band count
    int4 flags;                // vertex colours, flat, double, part number (from 1)
    float4 cut;                // plane normal and offset; zero normal means no cut
    float4 bands[16];
};

struct DVOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 uv;
    float3 color;
};

vertex DVOut dv_vertex(const device DVVertex *vertices [[buffer(0)]], constant DVFrame &frame [[buffer(1)]],
                       constant DVPart &part [[buffer(2)]], uint vid [[vertex_id]]) {
    DVVertex v = vertices[vid];
    float4 world = part.model * float4(float3(v.position), 1.0);
    DVOut out;
    out.position = frame.viewProjection * world;
    out.world = world.xyz;
    out.normal = (part.normalMatrix * float4(float3(v.normal), 0.0)).xyz;
    out.uv = float2(v.uv);
    out.color = float3(v.color);
    return out;
}

static bool dv_has_cut(constant DVPart &part) { return dot(part.cut.xyz, part.cut.xyz) > 0.0; }
static bool dv_removed(constant DVPart &part, float3 world) { return dv_has_cut(part) && dot(world, part.cut.xyz) > part.cut.w; }

struct DVColor {
    float4 color [[color(0)]];
    float coverage [[color(1)]];
};

fragment DVColor dv_fragment(DVOut in [[stage_in]], bool frontFacing [[front_facing]],
                             constant DVFrame &frame [[buffer(1)]], constant DVPart &part [[buffer(2)]]) {
    if (dv_removed(part, in.world)) discard_fragment();
    float3 base = part.color.rgb;
    int bandCount = int(part.surface.w);
    if (bandCount > 0) base = part.bands[clamp(int(floor((1.0 - in.uv.y) * float(bandCount))), 0, bandCount - 1)].rgb;
    if (part.flags.x != 0) base *= in.color;
    float3 V = normalize(frame.eye.xyz - in.world);
    float3 N = normalize(in.normal);
    bool interior = !frontFacing && dv_has_cut(part) && part.flags.z == 0;
    if (part.flags.y != 0) {
        N = normalize(cross(dfdx(in.world), dfdy(in.world)));
        if (dot(N, V) < 0.0) N = -N;
    } else if (!frontFacing) N = -N;
    float aa = clamp(length(fwidth(N)) * 0.5, 0.002, 0.1);
    float roughness = max(part.surface.x, clamp(length(fwidth(N)) * 0.8, 0.0, 0.5));
    float3 front = frame.front.xyz, right = frame.right.xyz;
    float3 L = mate_key_light(front, right);
    float3 color = frame.style.x != 0
        ? mate_illustrated(base, N, V, L, roughness, part.surface.y, aa)
        : mate_studio(base, N, V, L, mate_rim_light(front, right), front, right, roughness, part.surface.y);
    if (interior) {
        // The inside of a cut part: darker and cooler than the outside, with a fine engraved hatch.
        float spacing = max(4.0, frame.lines.x * 2.2);
        float hatch = step(0.5, fract((in.position.x + in.position.y) / spacing));
        color = base * float3(0.34, 0.36, 0.42) * (0.82 + 0.18 * hatch);
    }
    float alpha = clamp(part.surface.z, 0.0, 1.0);
    DVColor out;
    out.color = float4((color + part.emissive.rgb) * alpha, alpha);
    out.coverage = 1.0;
    return out;
}

fragment uint dv_id_fragment(DVOut in [[stage_in]], bool frontFacing [[front_facing]], constant DVPart &part [[buffer(2)]]) {
    if (dv_removed(part, in.world)) discard_fragment();
    bool interior = !frontFacing && dv_has_cut(part) && part.flags.z == 0;
    return uint(part.flags.w) * 2u + (interior ? 1u : 0u);
}

fragment uint dv_clear_id_fragment(DVOut in [[stage_in]], bool frontFacing [[front_facing]], constant DVPart &part [[buffer(2)]],
                                   depth2d<float, access::read> opaqueDepth [[texture(0)]]) {
    if (dv_removed(part, in.world)) discard_fragment();
    if (in.position.z > opaqueDepth.read(uint2(in.position.xy))) discard_fragment();
    bool interior = !frontFacing && dv_has_cut(part) && part.flags.z == 0;
    return uint(part.flags.w) * 2u + (interior ? 1u : 0u);
}

struct DVScreen { float4 position [[position]]; };

vertex DVScreen dv_screen_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    DVScreen out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

static float dv_line(float distance, float width) { return clamp(width + 1.0 - distance, 0.0, 1.0); }

fragment float4 dv_composite(DVScreen in [[stage_in]], constant DVFrame &frame [[buffer(0)]],
                             texture2d<float, access::read> shaded [[texture(0)]], texture2d<float, access::read> coverage [[texture(1)]],
                             texture2d<uint, access::read> ids [[texture(2)]], texture2d<uint, access::read> clearIds [[texture(3)]]) {
    int2 p = int2(in.position.xy);
    int2 size = int2(shaded.get_width(), shaded.get_height());
    float4 c = shaded.read(uint2(p));
    float covered = coverage.read(uint2(p)).r;
    if (covered <= 0.0) return float4(0.0);
    uint id = ids.read(uint2(p)).r, clearId = clearIds.read(uint2(p)).r;
    float inkWidth = frame.lines.x, seamWidth = frame.lines.y;
    int reach = int(ceil(max(inkWidth, seamWidth))) + 1;
    float silhouette = 1e9, seam = 1e9, cutEdge = 1e9, glassEdge = 1e9;
    for (int dy = -reach; dy <= reach; dy++) {
        for (int dx = -reach; dx <= reach; dx++) {
            float d = length(float2(dx, dy));
            if (d > float(reach) + 0.5 || (dx == 0 && dy == 0)) continue;
            uint2 q = uint2(clamp(p + int2(dx, dy), int2(0), size - 1));
            if (coverage.read(q).r <= 0.0) { silhouette = min(silhouette, d); continue; }
            uint other = ids.read(q).r, otherClear = clearIds.read(q).r;
            if (id != 0u && other != 0u && other != id) {
                if ((other >> 1) == (id >> 1)) cutEdge = min(cutEdge, d); else seam = min(seam, d);
            }
            if (clearId != 0u && otherClear != clearId) glassEdge = min(glassEdge, d);
        }
    }
    float ink = max(max(dv_line(silhouette, inkWidth), dv_line(cutEdge, inkWidth * 0.7)), 0.75 * dv_line(glassEdge, seamWidth));
    float darken = dv_line(seam, seamWidth) * frame.lines.z;
    float3 rgb = c.a > 0.0 ? c.rgb / c.a : float3(0.0);
    rgb *= 1.0 - darken;
    rgb = mix(rgb, frame.ink.rgb, ink);
    float alpha = max(c.a, mix(c.a, covered, ink));
    return float4(mate_encode(rgb) * alpha, alpha);
}
