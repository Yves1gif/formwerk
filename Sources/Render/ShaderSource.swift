// The Metal shaders, compiled when the app starts (device.makeLibrary(source:)).
// Kept as text so building needs no extra Metal toolchain download (Xcode 26 asks for one).
// Layouts must match RenderTypes.swift.

enum ShaderSource {
    static let code = #"""
#include <metal_stdlib>
using namespace metal;

// Layouts must match RenderTypes.swift.

struct Uniforms {
    float4x4 viewProj;
    float4 cameraPos;     // xyz; w: 1 = perspective, negative = orthographic (minus the eye distance)
    float4 viewDir;       // xyz: direction the camera looks
    float4 cameraRight;   // xyz: screen right in world space
    float4 cameraUp;      // xyz: screen up in world space
    float4 clipPlane;     // xyz normal, w = offset; geometry with dot(n,p) > w is cut away
    float2 viewport;      // drawable size in pixels
    float clipOn;
    float pixelScale;     // pixels per point
    float4 look;          // x: 1 = render look, y: studio brightness, z: ground height, w: ground shading height
    float4 bgTop;         // rgb = backdrop top, w: 1 = checkerboard
    float4 bgBottom;      // rgb = backdrop bottom, w = centre glow
    float4x4 keyProj;     // world → key shadow map (xy 0…1, z depth from the light)
    float4x4 floorProj;   // world → floor map (xy 0…1, z height above the ground)
    float4 keyLight;      // xyz: towards the key light, w: how much of its light a shadow takes
    float4 shadowInfo;    // x: world size of the key map, y: its texel, z: height of the floor map
};

struct MeshVertex {
    packed_float3 position;
    packed_float3 normal;
    uint face;
};

struct BodyUniforms {
    float4 color;
    float4 hoverColor;
    float4 selectColor;
    uint pickBase;        // body index << 20
    float alpha;
    float2 pad;
    float4 material;      // roughness, metallic, clearcoat, sheen
    float4 extra;         // x: 0 plain, 1 wood grain, 2 clear; z, w: working-look highlight sharpness, strength
};

struct MeshOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    uint face [[flat]];
};

// Direction from a point to the viewer. Without perspective it is the same everywhere.
static float3 to_eye(constant Uniforms &u, float3 p) {
    return u.cameraPos.w < 0 ? -u.viewDir.xyz : normalize(u.cameraPos.xyz - p);
}

// Moves a point a tiny bit towards the viewer, so lines win against the faces they lie on.
static float3 pull(constant Uniforms &u, float3 p, float k) {
    return p + (u.cameraPos.w < 0 ? u.viewDir.xyz * u.cameraPos.w : u.cameraPos.xyz - p) * k;
}

// Section view: everything on the positive side of the plane is cut away.
static bool clipped(constant Uniforms &u, float3 p) {
    return u.clipOn > 0.5 && dot(u.clipPlane.xyz, p) > u.clipPlane.w;
}

vertex MeshOut mesh_vertex(uint vid [[vertex_id]],
                           device const MeshVertex *verts [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]]) {
    MeshVertex v = verts[vid];
    MeshOut o;
    float3 p = float3(v.position);
    o.position = u.viewProj * float4(p, 1);
    o.world = p;
    o.normal = float3(v.normal);
    o.face = v.face;
    return o;
}

// MARK: - Shadows

struct DepthOut {
    float4 position [[position]];
    float3 world;
};

// Draws the bodies into a shadow map; `proj` maps to 0…1 (y down, like a texture).
vertex DepthOut depth_vertex(uint vid [[vertex_id]],
                             device const MeshVertex *verts [[buffer(0)]],
                             constant float4x4 &proj [[buffer(2)]]) {
    float3 p = float3(verts[vid].position);
    float4 c = proj * float4(p, 1);
    DepthOut o;
    o.position = float4(c.x * 2.0 - 1.0, 1.0 - c.y * 2.0, c.z, 1.0);
    o.world = p;
    return o;
}

fragment void depth_fragment(DepthOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    if (clipped(u, in.world)) discard_fragment();
}

constexpr sampler shadow_compare(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
constexpr sampler shadow_read(coord::normalized, filter::nearest, address::clamp_to_edge);

// Evenly spread points in a disc (golden-angle spiral).
static float2 spiral(int i, int count, float turn) {
    float r = sqrt((float(i) + 0.5) / float(count));
    float a = float(i) * 2.39996323 + turn;
    return float2(cos(a), sin(a)) * r;
}

// A fixed pattern of turns per pixel: breaks up banding without visible grain.
static float pixel_turn(float2 px) {
    return fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715)))) * 6.2831853;
}

// How much of the key light reaches a point on a body (1 = all of it). Soft over a few texels.
static float key_light(constant Uniforms &u, depth2d<float> keyMap, float3 world, float3 n) {
    if (u.keyLight.w <= 0.0) return 1.0;
    float texel = u.shadowInfo.y;
    // Step off the surface along its normal, more at grazing light, so it doesn't shadow itself.
    float slope = 1.0 - saturate(dot(n, u.keyLight.xyz));
    float3 p = world + n * (u.shadowInfo.x * texel * (1.5 + 3.0 * slope));
    float3 c = (u.keyProj * float4(p, 1)).xyz;
    if (any(c.xy < 0.0) || any(c.xy > 1.0)) return 1.0;
    float ref = min(c.z - 0.0006, 0.9995);
    float lit = 0.0;
    for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++)
            lit += keyMap.sample_compare(shadow_compare, c.xy + (float2(x, y) - 1.5) * texel * 1.6, ref);
    return lit / 16.0;
}

// MARK: - Render look (physically based shading in a procedural studio)

// A soft-edged rectangular light card. p: where the view ray meets the card's wall.
static float soft_card(float2 p, float2 centre, float2 halfSize, float soft) {
    float2 q = abs(p - centre) - halfSize;
    return 1.0 - smoothstep(-soft, soft, max(q.x, q.y));
}

// The studio the part stands in, seen in direction d (x: right of the camera, y: away from it, z: up).
// A grey room with a big softbox above, a warm strip light on the left, a weak cool one on the right
// and a thin strip behind. Rough surfaces see it blurred: the card edges widen with roughness.
static float3 studio_env(float3 d, float rough, float ambient) {
    float soft = 0.06 + rough * 0.9;
    float3 floorC = float3(0.30, 0.29, 0.28);
    float3 wallC = float3(0.42, 0.43, 0.45);
    float3 ceilC = float3(0.62, 0.64, 0.68);
    float3 c = mix(floorC, mix(wallC, ceilC, saturate(d.z)), smoothstep(-0.05 - soft, 0.05 + soft, d.z)) * ambient;
    float gain = 1.0 - 0.45 * rough;
    if (d.z > 0.05) c += float3(1.90, 1.90, 1.95) * gain * soft_card(d.xy / d.z, float2(-0.10, -0.25), float2(0.85, 0.60), soft);
    if (d.x < -0.05) c += float3(1.50, 1.42, 1.30) * gain * soft_card(d.yz / (-d.x), float2(-0.30, 0.55), float2(0.70, 0.40), soft);
    if (d.x > 0.05) c += float3(0.45, 0.50, 0.60) * gain * soft_card(d.yz / d.x, float2(-0.20, 0.35), float2(0.50, 0.50), soft);
    if (d.y > 0.05) c += float3(1.10, 1.10, 1.15) * gain * soft_card(d.xz / d.y, float2(0.20, 0.75), float2(1.00, 0.14), soft);
    return c;
}

// Cook-Torrance highlight of one light (GGX distribution, Smith-Schlick visibility, Schlick Fresnel),
// already multiplied by N·L.
static float3 ggx_highlight(float3 n, float3 v, float3 l, float3 f0, float a) {
    float nl = saturate(dot(n, l));
    if (nl <= 0.0) return float3(0.0);
    float3 hv = normalize(l + v);
    float nh = saturate(dot(n, hv));
    float nv = saturate(dot(n, v)) + 1e-4;
    float vh = saturate(dot(v, hv));
    float a2 = a * a;
    float dd = nh * nh * (a2 - 1.0) + 1.0;
    float D = a2 / (3.14159265 * dd * dd);
    float k = a * 0.5;
    float V = 0.25 / ((nl * (1.0 - k) + k) * (nv * (1.0 - k) + k));
    float3 F = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
    return F * (min(D * V, 12.0) * nl * 3.14159265);
}

// How much of the studio a surface mirrors, by roughness and view angle (Karis' mobile fit).
static float3 env_brdf(float3 f0, float rough, float nv) {
    float4 c0 = float4(-1.0, -0.0275, -0.572, 0.022);
    float4 c1 = float4(1.0, 0.0425, 1.04, -0.04);
    float4 r = rough * c0 + c1;
    float a004 = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
    float2 ab = float2(-1.04, 1.04) * a004 + r.zw;
    return f0 * ab.x + ab.y;
}

// Highlights roll off softly instead of clipping; colours below 0.6 stay exactly as lit. Then to display values.
static float3 to_display(float3 c) {
    c = max(c, float3(0.0));
    float3 lo = min(c, float3(0.6));
    float3 over = max(c - float3(0.6), float3(0.0));
    c = lo + 0.4 * (float3(1.0) - exp(-over * 2.5));
    return pow(c, float3(1.0 / 2.2));
}

static float4 render_look(constant Uniforms &u, constant BodyUniforms &b, float3 world, float3 n, float3 v, uchar state, float lit) {
    float rough = clamp(b.material.x, 0.05, 1.0);
    float metal = saturate(b.material.y);
    float coat = saturate(b.material.z);
    float sheen = b.material.w;
    float kind = b.extra.x;
    float ambient = u.look.y;

    float3 base = pow(max(b.color.rgb, float3(0.0)), float3(2.2));   // display → linear light
    if (kind > 0.5 && kind < 1.5) {
        // Wood-fill: fine layers of slightly different tone, wavy like grain. Fades out before it could shimmer.
        float phase = world.z * 2.4 + 1.3 * sin(world.x * 0.31 + world.y * 0.23) + 0.6 * sin(world.y * 0.9);
        float g = 0.5 + 0.5 * sin(phase);
        float fade = 1.0 - smoothstep(0.5, 1.8, fwidth(phase));
        base *= mix(1.0, mix(0.78, 1.08, g), fade);
    }
    if (kind > 1.5) base *= 0.35;   // clear: little colour of its own, mostly reflections

    // The studio turns with the camera around the vertical axis (like a turntable), so the part is
    // well lit from every side, while tilting the view still moves the reflections.
    float3 R = u.cameraRight.xyz;
    float3 Bk = cross(float3(0.0, 0.0, 1.0), R);
    float3 Z = float3(0.0, 0.0, 1.0);
    float3 keyL = u.keyLight.xyz;
    float3 fillL = normalize(0.75 * R - 0.50 * Bk + 0.25 * Z);
    float3 rimL = normalize(0.25 * R + 0.75 * Bk + 0.60 * Z);
    float3 keyC = float3(0.90, 0.86, 0.80) * lit;
    float3 fillC = float3(0.20, 0.22, 0.26);
    float3 rimC = float3(0.30, 0.30, 0.32);

    float nv = saturate(dot(n, v));
    float3 albedo = base * (1.0 - metal);
    float3 f0 = mix(float3(0.04), base, metal);
    float a = rough * rough;

    // Gentle grounding instead of real ambient occlusion: sides and undersides get a little darker
    // towards the ground the part stands on.
    float lift = saturate((world.z - u.look.z) / max(u.look.w, 1e-3));
    float occ = mix(mix(0.70, 1.0, lift), 1.0, saturate(n.z));

    // Diffuse: soft-wrapped key and fill plus the room's light from above and below.
    float keyD = saturate((dot(n, keyL) + 0.2) / 1.2);
    float fillD = saturate((dot(n, fillL) + 0.4) / 1.4);
    float3 room = mix(float3(0.20, 0.195, 0.19), float3(0.40, 0.41, 0.44), 0.5 + 0.5 * n.z) * ambient * occ;
    float3 diffuse = albedo * (room + keyD * keyC + fillD * fillC);

    // Highlights from the three lights, then the studio mirrored in the surface.
    float3 spec = ggx_highlight(n, v, keyL, f0, a) * keyC
                + ggx_highlight(n, v, fillL, f0, a) * fillC
                + ggx_highlight(n, v, rimL, f0, a) * rimC;
    float3 r = reflect(-v, n);
    float3 rs = float3(dot(r, R), dot(r, Bk), r.z);
    float specOcc = mix(occ, 1.0, 0.5);
    spec += studio_env(rs, rough, ambient) * env_brdf(f0, rough, nv) * specOcc;

    float rimGlow = pow(1.0 - nv, 3.0);
    float3 c = diffuse + spec + sheen * rimGlow * 0.3 * mix(float3(1.0), base, 0.5);

    // Clearcoat: a thin glossy layer over everything (resin, PETG, clear).
    float coatF = 0.0;
    float3 coatSpec = float3(0.0);
    if (coat > 0.001) {
        coatF = (0.04 + 0.96 * pow(1.0 - nv, 5.0)) * coat;
        coatSpec = studio_env(rs, 0.08, ambient) * coatF * specOcc;
        c = c * (1.0 - coatF) + coatSpec;
    }

    // A picked body keeps a thin Signal Orange outline glow, so you can see what the material applies to.
    // (Saved pictures are rendered without any selection.)
    if (state == 2) c += pow(max(b.selectColor.rgb, float3(0.0)), float3(2.2)) * (0.15 + 0.85 * pow(1.0 - nv, 2.0)) * 0.55;

    float alpha = b.alpha;
    if (kind > 1.5) {
        // Clear: see-through face-on, solid where it mirrors the lights and at grazing angles.
        float lum = dot(spec + coatSpec, float3(0.3, 0.6, 0.1));
        alpha = saturate(b.alpha * (0.30 + 0.55 * pow(1.0 - nv, 2.5)) + lum * 0.9);
    }
    return float4(to_display(c), alpha);
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]],
                              bool front [[front_facing]],
                              constant Uniforms &u [[buffer(1)]],
                              constant BodyUniforms &b [[buffer(2)]],
                              device const uchar *faceState [[buffer(3)]],
                              depth2d<float> keyMap [[texture(0)]]) {
    if (clipped(u, in.world)) discard_fragment();
    float3 n = normalize(in.normal);
    float3 toEye = to_eye(u, in.world);
    // Back faces only show through a section cut: draw them as a flat cap colour.
    if (!front && dot(n, toEye) < 0) {
        // Clear bodies in the render look show their front skin only.
        if (u.look.x > 0.5 && b.extra.x > 1.5) discard_fragment();
        return float4(b.color.rgb * 0.55, 1);
    }
    if (dot(n, toEye) < 0) n = -n;
    float lit = mix(1.0 - u.keyLight.w, 1.0, key_light(u, keyMap, in.world, n));
    if (u.look.x > 0.5) return render_look(u, b, in.world, n, toEye, faceState[in.face], lit);

    // The key light stands to the upper left and turns with the view, like a part on a turntable: every side
    // reads the same way and the shadows stay calm. A weak cool fill and a rim light are fixed to the camera.
    float3 F = u.viewDir.xyz, R = u.cameraRight.xyz, U = u.cameraUp.xyz;
    float3 keyL  = u.keyLight.xyz;
    float3 fillL = normalize(-F * 0.80 - U * 0.10 + R * 0.60);
    float3 rimL  = normalize( F * 0.60 + U * 0.70 + R * 0.20);
    // Wrapped diffuse: soft terminator instead of a hard light/shadow line.
    float key  = saturate((dot(n, keyL) + 0.18) / 1.18) * lit;
    float fill = saturate((dot(n, fillL) + 0.40) / 1.40);
    float rimD = saturate(dot(n, rimL));
    // Hemispheric ambient in world space: sky above (Z up), a little warm bounce from below; darker near the ground.
    float hemi = 0.5 + 0.5 * n.z;
    float lift = saturate((in.world.z - u.look.z) / max(u.look.w, 1e-3));
    float occ = mix(mix(0.82, 1.0, lift), 1.0, saturate(n.z));
    float3 ambient = mix(float3(0.36, 0.355, 0.36), float3(0.53, 0.55, 0.59), hemi) * occ;
    float nv = saturate(dot(n, toEye));
    float3 h = normalize(keyL + toEye);
    // The material only changes the highlight here (48 / 0.16 without one); the render look does the rest.
    float spec = pow(saturate(dot(n, h)), max(b.extra.z, 1.0)) * b.extra.w * lit;
    float fresnel = pow(1.0 - nv, 4.0);

    float3 base = b.color.rgb;
    uchar state = faceState[in.face];
    if (state == 1) base = mix(base, b.hoverColor.rgb, 0.35);
    else if (state == 2) base = mix(base, b.selectColor.rgb, 0.78);
    else if (state == 3) base = mix(base, float3(1.0, 0.55, 0.1), 0.75);   // overhang
    else if (state == 4) base = mix(base, float3(0.95, 0.15, 0.2), 0.75);  // thin wall

    float3 light = ambient + key * float3(0.56, 0.545, 0.52) + fill * float3(0.17, 0.18, 0.20);
    float3 c = base * light + spec + rimD * 0.05 + fresnel * 0.09;
    if (state == 2) c = max(c, base * 0.80);   // a picked face never sinks into the shadow
    // Bright faces roll off softly instead of clipping to flat white.
    float3 over = max(c - 0.82, 0.0);
    c = min(c, 0.82) + 0.18 * (1.0 - exp(-over / 0.18));
    return float4(c, b.alpha);
}

fragment uint mesh_pick(MeshOut in [[stage_in]], constant Uniforms &u [[buffer(1)]], constant BodyUniforms &b [[buffer(2)]]) {
    if (clipped(u, in.world)) discard_fragment();
    return b.pickBase | in.face;
}

// MARK: - Lines (screen-space quads, one instance per segment)

struct LineSegment {
    packed_float3 a;
    packed_float3 b;
    packed_float4 color;
    float width;          // points
    uint pick;            // 0 = not pickable
};

struct LineOut {
    float4 position [[position]];
    float4 color;
    uint pick [[flat]];
    float across;         // pixels from the line's centre (signed)
    float halfWidth [[flat]];  // half the line's width in pixels
    float3 world;
};

vertex LineOut line_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           device const LineSegment *segs [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]],
                           constant float &widthScale [[buffer(2)]]) {
    LineSegment s = segs[iid];
    float3 a = float3(s.a), b = float3(s.b);
    // Pull lines a tiny bit towards the camera (in world space, so it works at every depth)
    // so they win against the faces they lie on but stay hidden behind other faces.
    a = pull(u, a, 0.0015);
    b = pull(u, b, 0.0015);
    float4 ca = u.viewProj * float4(a, 1);
    float4 cb = u.viewProj * float4(b, 1);
    // Keep both ends in front of the camera.
    if (ca.w < 1e-4) ca = mix(ca, cb, (1e-4 - ca.w) / (cb.w - ca.w));
    if (cb.w < 1e-4) cb = mix(cb, ca, (1e-4 - cb.w) / (ca.w - cb.w));
    float2 sa = ca.xy / ca.w * u.viewport * 0.5;
    float2 sb = cb.xy / cb.w * u.viewport * 0.5;
    float2 d = sb - sa;
    float len = length(d);
    float2 dir = len > 1e-5 ? d / len : float2(1, 0);
    float2 perp = float2(-dir.y, dir.x);
    // Whole-pixel widths stay crisp on Retina (1.1 pt → 2 px at 2×, 3 px at 3×); one extra pixel
    // on each side holds the anti-aliased fringe.
    float hw = max(round(s.width * u.pixelScale * widthScale), 1.0) * 0.5;
    float w = hw + 1.0;

    // 0,1,2 / 2,1,3 → corners (end, side)
    uint corner = (vid == 0) ? 0 : (vid == 1 || vid == 4) ? 1 : (vid == 2 || vid == 3) ? 2 : 3;
    bool atB = corner == 1 || corner == 3;
    float side = (corner == 2 || corner == 3) ? 1.0 : -1.0;
    float4 c = atB ? cb : ca;
    // Solid lines overlap at the joints so bends have no gaps; see-through ones would show dots there.
    float cap = s.color[3] > 0.99 ? hw : 0.0;
    float2 sp = (atB ? sb : sa) + perp * side * w + dir * (atB ? cap : -cap);
    LineOut o;
    // Pull lines slightly towards the camera so they win against the faces they lie on.
    o.position = float4(sp / (u.viewport * 0.5) * c.w, c.z, c.w);
    o.color = float4(s.color);
    o.pick = s.pick;
    o.across = side * w;
    o.halfWidth = hw;
    o.world = atB ? b : a;
    return o;
}

fragment float4 line_fragment(LineOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    if (clipped(u, in.world - u.clipPlane.xyz * 0.01)) discard_fragment();
    // A one-pixel coverage ramp centred on the true edge: crisp, on top of MSAA.
    float alpha = in.color.a * saturate(in.halfWidth + 0.5 - abs(in.across));
    return float4(in.color.rgb, alpha);
}

struct GridUniforms {
    float4 center;        // xyz on the plane, w = radius where the grid has faded out
    float4 normal;        // xyz = plane normal
};

// Grid lines: like line_fragment, but fading out with distance and towards the horizon.
fragment float4 grid_fragment(LineOut in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                              constant GridUniforms &g [[buffer(2)]]) {
    if (clipped(u, in.world - u.clipPlane.xyz * 0.01)) discard_fragment();
    float alpha = in.color.a * saturate(in.halfWidth + 0.5 - abs(in.across));
    float r = g.center.w;
    float d = distance(in.world, g.center.xyz);
    alpha *= 1.0 - smoothstep(r * 0.3, r, d);
    // Where the plane turns edge-on the lines crowd into moiré: let them go.
    float3 toEye = to_eye(u, in.world);
    alpha *= smoothstep(0.03, 0.22, abs(dot(toEye, g.normal.xyz)));
    if (alpha < 0.002) discard_fragment();
    return float4(in.color.rgb, alpha);
}

fragment uint line_pick(LineOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    if (in.pick == 0 || clipped(u, in.world - u.clipPlane.xyz * 0.01)) discard_fragment();
    return in.pick;
}

// MARK: - Points (round sprites)

struct PointSprite {
    packed_float3 p;
    packed_float4 color;
    float size;           // points
    uint pick;
};

struct PointOut {
    float4 position [[position]];
    float4 color;
    float2 uv;
};

vertex PointOut point_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                             device const PointSprite *pts [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]]) {
    PointSprite s = pts[iid];
    float3 wp = float3(s.p);
    wp = pull(u, wp, 0.003);
    float4 c = u.viewProj * float4(wp, 1);
    float2 corners[6] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(-1,1), float2(1,-1), float2(1,1) };
    float2 k = corners[vid];
    float r = s.size * u.pixelScale * 0.5;
    PointOut o;
    o.position = c + float4(k * r / (u.viewport * 0.5) * c.w, 0, 0);
    o.color = float4(s.color);
    o.uv = k;
    return o;
}

fragment float4 point_fragment(PointOut in [[stage_in]]) {
    float d = length(in.uv);
    if (d > 1.0) discard_fragment();
    // White ring around a coloured dot reads well on any background.
    float3 c = d > 0.62 ? float3(1) : in.color.rgb;
    return float4(c, in.color.a * smoothstep(1.0, 0.85, d));
}

// MARK: - Backdrop (render look: one screen-filling triangle drawn first, in the same pass)

struct BackdropOut {
    float4 position [[position]];
};

vertex BackdropOut backdrop_vertex(uint vid [[vertex_id]]) {
    BackdropOut o;
    o.position = float4((vid == 1) ? 3.0 : -1.0, (vid == 2) ? 3.0 : -1.0, 1.0, 1.0);
    return o;
}

fragment float4 backdrop_fragment(BackdropOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float2 px = in.position.xy;
    float2 uv = px / max(u.viewport, float2(1.0));
    float3 c;
    if (u.bgTop.w > 0.5) {
        // "Transparent" on screen: the usual checkerboard (saved pictures get real transparency instead).
        float2 cell = floor(px / (10.0 * max(u.pixelScale, 1.0)));
        float odd = fmod(cell.x + cell.y, 2.0);
        c = mix(float3(0.78), float3(0.88), odd);
    } else {
        c = mix(u.bgTop.rgb, u.bgBottom.rgb, smoothstep(0.0, 1.0, uv.y));
        float2 d = (uv - float2(0.5, 0.58)) * float2(u.viewport.x / max(u.viewport.y, 1.0), 1.0);
        c *= 1.0 + u.bgBottom.w * exp(-dot(d, d) * 3.0);
        // A little noise hides the steps of a smooth 8-bit gradient.
        float noise = fract(sin(dot(px, float2(12.9898, 78.233))) * 43758.5453);
        c += (noise - 0.5) / 255.0;
    }
    return float4(saturate(c), 1.0);
}

// MARK: - Shadows on the ground (one patch under all bodies)

struct Floor {
    float4 rect;          // minX, minY, maxX, maxY
    float4 params;        // ground z, reach of the contact shadow, its darkness, darkness of the cast shadow
};

struct FloorOut {
    float4 position [[position]];
    float3 world;
    float2 uv;
};

vertex FloorOut floor_vertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(1)]],
                             constant Floor &f [[buffer(2)]]) {
    float2 corners[6] = { float2(0,0), float2(1,0), float2(0,1), float2(0,1), float2(1,0), float2(1,1) };
    float2 k = corners[vid];
    float3 p = float3(mix(f.rect.xy, f.rect.zw, k), f.params.x);
    FloorOut o;
    o.position = u.viewProj * float4(p, 1);
    o.world = p;
    o.uv = k;
    return o;
}

fragment float4 floor_fragment(FloorOut in [[stage_in]], constant Uniforms &u [[buffer(1)]],
                               constant Floor &f [[buffer(2)]],
                               depth2d<float> keyMap [[texture(0)]],
                               depth2d<float> floorMap [[texture(1)]]) {
    float turn = pixel_turn(in.position.xy);

    // Contact: how much of the sky just above the ground is covered by something low overhead.
    float2 perMM = float2(length(float3(u.floorProj[0][0], u.floorProj[1][0], u.floorProj[2][0])),
                          length(float3(u.floorProj[0][1], u.floorProj[1][1], u.floorProj[2][1])));
    float2 at = (u.floorProj * float4(in.world, 1)).xy;
    float contact = 0.0;
    const int taps = 28;
    for (int i = 0; i < taps; i++) {
        float2 k = spiral(i, taps, turn);
        k *= length(k);                       // denser in the middle: dark at the part, long soft tail
        float z = floorMap.sample(shadow_read, at + k * f.params.y * perMM);
        if (z < 0.9999) contact += exp(-z * u.shadowInfo.z / (f.params.y * 0.45));
    }
    contact = contact / float(taps) * f.params.z;

    // Cast by the key light: sharp where the part touches the ground, softer the higher the edge above it.
    float cast = 0.0;
    if (u.keyLight.w > 0.0) {
        float3 c = (u.keyProj * float4(in.world, 1)).xyz;
        float ref = min(c.z - 0.0008, 0.9995);
        float found = 0.0, sum = 0.0;
        for (int i = 0; i < 16; i++) {
            float2 q = c.xy + spiral(i, 16, turn) * 0.05;
            if (any(q < 0.0) || any(q > 1.0)) continue;
            float z = keyMap.sample(shadow_read, q);
            if (z < ref) { found += 1.0; sum += z; }
        }
        if (found > 0.0) {
            float soft = clamp((c.z - sum / found) * 0.16, u.shadowInfo.y * 2.0, 0.07);
            const int n = 24;
            for (int i = 0; i < n; i++) {
                float2 q = c.xy + spiral(i, n, turn) * soft;
                if (any(q < 0.0) || any(q > 1.0)) continue;
                cast += 1.0 - keyMap.sample_compare(shadow_compare, q, ref);
            }
            cast = cast / float(n) * f.params.w;
        }
    }
    float a = 1.0 - (1.0 - contact) * (1.0 - cast);
    float2 border = min(in.uv, 1.0 - in.uv);
    a *= smoothstep(0.0, 0.12, min(border.x, border.y));
    return float4(0.02, 0.03, 0.07, a);
}

// MARK: - Flat translucent triangles (sketch regions)

struct FlatUniforms { float4 color; };

vertex float4 flat_vertex(uint vid [[vertex_id]],
                          device const packed_float3 *pos [[buffer(0)]],
                          constant Uniforms &u [[buffer(1)]]) {
    float3 p = float3(pos[vid]);
    p = pull(u, p, 0.0008);
    return u.viewProj * float4(p, 1);
}

fragment float4 flat_fragment(constant FlatUniforms &f [[buffer(0)]]) {
    return f.color;
}

"""#
}
