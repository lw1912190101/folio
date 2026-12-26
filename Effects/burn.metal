// @name Burn
// @name.zh 燃烧
// @author Folio
// @description A ragged white-hot ember front sweeps the window with active-band culling and rising sparks.
// @description.zh 一道参差白热火线沿随机方向扫过窗口，焦边脆裂、火星升腾，极速轻量渲染。
// @duration 0.95
// @padding 60
// @events close, quit, minimize
// @exit hybrid
// @param roughness 1 0..1.5 0.05 Flame roughness|火焰起伏

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t >= 1.0) return float4(0.0);
    bool photo = u.hasSnapshot != 0;
    if (photo && t <= 0.0) return sampleWindow(tex, u, p);

    float S = u.scale;
    float E = smoothstep(0.0, 1.0, t);
    // Motion follows authored time. The ember flicker and twinkle keep
    // their real-time frequencies, even at high playback speeds.
    float motion = t * 0.95;

    // Burn direction chosen by seed (mostly climbing upward).
    float pick = fract(u.seed * 5.17);
    float2 dir = pick < 0.45 ? float2(0.0, -1.0)
               : (pick < 0.65 ? float2(1.0, 0.0)
               : (pick < 0.85 ? float2(-1.0, 0.0) : normalize(float2(1.0, -1.0))));

    float2 c = windowCenter(u);
    float2 hs = u.win.zw * 0.5;
    float ext = abs(dir.x) * hs.x + abs(dir.y) * hs.y;

    // Signed distance d (in pt) to the moving fireline: positive = unburnt, negative = burnt.
    // 60 pt margins at both ends ensure t=0 is 100% untouched (d > 36) and t=1 is 100% empty (d < -60).
    float front = photo ? mix(-ext - 60.0 * S, ext + 60.0 * S, E)
                        : mix(-0.68 * ext, ext + 60.0 * S, easeInOutQuad(t));
    float d = (dot(p - c, dir) - front) / S;

    // Active-band culling: untouched pixels and burnt-away pixels exit immediately.
    if (d > 36.0) return photo ? sampleWindow(tex, u, p) : float4(0.0);
    if (d < -60.0) return float4(0.0);

    float4 orig = photo ? sampleWindow(tex, u, p) : float4(0.0);
    float winMask = smoothstep(18.0 * S, 0.0, windowSDF(u, p));
    if (orig.a <= 0.001 && winMask <= 0.001) return float4(0.0);

    // Organic flame tongues: coarse 42 pt noise (+-18 pt) plus crisp 11 pt crackle (+-3 pt).
    float n1 = noise(p / (42.0 * S) + u.seed * 31.0) * 2.0 - 1.0;
    float n2 = noise(p / (11.0 * S) + float2(7.3, -motion * 4.0)) * 2.0 - 1.0;
    float e = d + 18.0 * u.params.x * n1 + 3.0 * u.params.x * n2;

    // Smooth boundary fade only in the outermost 3 pt of the active culling band so waves/sparks never clip.
    float bandFade = smoothstep(-60.0, -57.0, d) * smoothstep(36.0, 33.0, d);

    // Window coverage & warm scorch ahead of the flame.
    float cov = smoothstep(-1.2, 1.2, e);
    float scorch = smoothstep(16.0, 0.0, e) * cov;
    float3 charredEdge = orig.rgb * mix(float3(1.0), float3(0.42, 0.21, 0.09), scorch * scorch * 0.88);
    float4 col = float4(charredEdge * cov, orig.a * cov);

    // Charred rim immediately behind the white-hot front.
    float charBand = smoothstep(-5.5, -1.2, e) * (1.0 - cov) * orig.a;
    col = over(col, premul(float3(0.09, 0.04, 0.02), charBand * 0.88));

    // Incandescent white-hot core (1.6 pt) + vivid ember rim (3.4 pt).
    float flick = 0.82 + 0.36 * noise(p / (8.0 * S) + float2(u.time * 11.0, -u.time * 6.0));
    // A broken trail of independent embers replaces the photo and its charred edge.
    float fuel = photo ? orig.a : winMask * smoothstep(-0.5, 0.6, n1 + 0.64 * n2);
    float hot  = exp(-abs(e) / 3.4) * fuel * flick * bandFade;
    float core = exp(-abs(e) / 1.6) * fuel * bandFade;
    float3 emberRGB = mix(float3(1.0, 0.32, 0.05), float3(1.0, 0.95, 0.78), clamp(core * 1.15, 0.0, 1.0));
    col.rgb += emberRGB * hot * 1.48;
    col.a = clamp(col.a + hot * 0.62, 0.0, 1.0);

    // Hashed sparks trailing inside -36 < e < -3 on a 13 pt grid (1-cell lookup, center constrained in [0.30, 0.70]).
    if (e < -3.0 && e > -36.0 && winMask > 0.0) {
        float cell = 13.0 * S;
        float2 drift = (-dir * 38.0 + float2(0.0, -44.0)) * S * motion;
        float2 sp = p - drift;
        float2 cid = floor(sp / cell);
        float h = hash21(cid + u.seed * 19.0);
        if (h > 0.56) {
            float2 jitter = (0.30 + 0.40 * hash22(cid * 1.37 + 3.1)) * cell;
            float2 center = cid * cell + jitter;
            float dist = length(sp - center) / S;
            float rad = 1.8 + 0.8 * hash11(h * 23.0);
            float twinkle = 0.70 + 0.30 * sin(u.time * 24.0 + h * 70.0);
            float sparkFade = smoothstep(-36.0, -18.0, e) * smoothstep(-3.0, -7.0, e)
                            * bandFade * winMask;
            float intensity = (smoothstep(rad * 1.45, 0.0, dist) + 0.35 * exp(-dist / (rad * 1.8)))
                            * twinkle * sparkFade;
            float3 sCol = mix(float3(1.0, 0.40, 0.07), float3(1.0, 0.92, 0.60), hash11(h * 11.0));
            col.rgb += sCol * intensity * 1.35;
            col.a = clamp(col.a + intensity * 0.60, 0.0, 1.0);
        }
    }

    return photo ? col : col * (1.0 - smoothstep(0.62, 1.0, t));
}
