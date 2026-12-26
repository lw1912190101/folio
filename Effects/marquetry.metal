// @name Marquetry
// @name.zh 镶拼
// @author Folio
// @description Splits the window along two diagonal inlaid seams into three gliding panels with gilded edges.
// @description.zh 沿两道斜缝将窗口分为三块镶拼饰板，嵌边描金并沿法向错位滑散。
// @duration 0.68
// @padding 64
// @events close, quit, minimize
// @param distance 1 0.3..1.7 0.05 Separation|分离距离

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float E = smoothstep(0.0, 1.0, t);

    // Diagonal partition coordinate z = (uv.x + 0.45*uv.y) / 1.45, split at 1/3 and 2/3.
    float2 gradZ = float2(1.0 / u.win.z, 0.45 / u.win.w) / 1.45;
    float gradLen = length(gradZ);
    float2 nHat = gradZ / max(gradLen, 1e-6);

    float disp = 36.0 * s * E * u.params.x;
    const float c1 = 1.0 / 3.0;
    const float c2 = 2.0 / 3.0;

    // Panels pull apart along -nHat, 0, +nHat -> strictly non-overlapping; test candidates before sampling once.
    float2 src = float2(0.0);
    float seamDistZ = 1e6;
    bool hit = false;

    // Panel 0 (z < 1/3, shifted by -disp * nHat).
    {
        float2 cand = p + disp * nHat;
        float2 uv = toWindowUV(u, cand);
        float z = (uv.x + 0.45 * uv.y) / 1.45;
        if (z < c1 && uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
            src = cand;
            seamDistZ = c1 - z;
            hit = true;
        }
    }
    // Panel 1 (1/3 <= z < 2/3, stationary center inlay).
    if (!hit) {
        float2 cand = p;
        float2 uv = toWindowUV(u, cand);
        float z = (uv.x + 0.45 * uv.y) / 1.45;
        if (z >= c1 && z < c2 && uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
            src = cand;
            seamDistZ = min(z - c1, c2 - z);
            hit = true;
        }
    }
    // Panel 2 (z >= 2/3, shifted by +disp * nHat).
    if (!hit) {
        float2 cand = p - disp * nHat;
        float2 uv = toWindowUV(u, cand);
        float z = (uv.x + 0.45 * uv.y) / 1.45;
        if (z >= c2 && uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
            src = cand;
            seamDistZ = z - c2;
            hit = true;
        }
    }

    if (!hit) return float4(0.0);

    float4 col = sampleWindowSharp(tex, u, src);
    if (col.a <= 0.001) return float4(0.0);

    // Exact perpendicular distance in points to the nearest diagonal seam.
    float seamDistPt = seamDistZ / max(gradLen * s, 1e-6);

    // Two-tone inlaid brass bevel: bright light gold on the outer 1.4 pt lip -> deep antique brass at 2.2..3.4 pt.
    // Reads crisply on both dark windows (gold lip) and white windows (antique brass step).
    float splitVis = smoothstep(0.0, 0.14, t);
    float bevelMask = (1.0 - smoothstep(2.6, 3.4, seamDistPt)) * splitVis;
    float3 lightGold = float3(1.00, 0.91, 0.64);
    float3 darkBrass = float3(0.72, 0.45, 0.17);
    float3 metalCol = mix(lightGold, darkBrass, smoothstep(1.4, 2.2, seamDistPt));
    col.rgb = mix(col.rgb, metalCol * col.a, bevelMask * 0.95);

    // Anti-aliased cut edge once separated.
    float edgeAA = mix(1.0, smoothstep(0.0, 0.55, seamDistPt), smoothstep(0.0, 0.05, t));

    // Clean fade during the final 35%.
    float fade = 1.0 - smoothstep(0.65, 1.0, t);
    return col * edgeAA * fade;
}
