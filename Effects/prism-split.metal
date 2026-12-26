// @name Prism Split
// @name.zh 棱镜色散
// @author Folio
// @description Slices the window into three broad crystal facets that refract apart with cyan, coral, and gold dispersion.
// @description.zh 窗口沿两道晶面切分为三块棱镜三角面，分别折射青、珊瑚、琥珀金光并向三方滑散。
// @duration 0.66
// @padding 72
// @events close, quit, minimize
// @param distance 1 0.25..1.75 0.05 Separation|分离距离

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float E = smoothstep(0.0, 1.0, t);
    float2 c = windowCenter(u);

    // Partition the window cleanly around its center into three 120° crystal wedges (slightly tilted for dynamism).
    // Shifting each wedge outward along its exact bisector guarantees strictly non-overlapping separation.
    float flip = u.seed < 0.5 ? 1.0 : -1.0;
    float2x2 tilt = rot(0.18 * flip);
    float2 b0 = tilt * float2(-0.8660254 * flip, -0.5); // Cyan facet
    float2 b1 = tilt * float2( 0.8660254 * flip, -0.5); // Coral facet
    float2 b2 = tilt * float2( 0.0,               1.0); // Gold facet

    float disp = 46.0 * s * E * u.params.x;
    float2 shift0 = b0 * disp;
    float2 shift1 = b1 * disp;
    float2 shift2 = b2 * disp;

    float2 src = float2(0.0);
    float cutDistPx = 1e6;
    float3 tint = float3(1.0);
    bool hit = false;

    // Test Wedge 0 (Cyan facet): closest to bisector b0 (strictly larger dot than b1 and b2)
    {
        float2 cand = p - shift0;
        float2 rel = cand - c;
        float d01 = dot(rel, b0 - b1); // > 0 means closer to b0 than b1
        float d02 = dot(rel, b0 - b2);
        if (d01 >= 0.0 && d02 >= 0.0) {
            float2 uv = toWindowUV(u, cand);
            if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
                src = cand;
                cutDistPx = min(d01, d02) / 1.7320508; // |b0 - b1| = sqrt(3)
                tint = float3(0.32, 0.90, 0.86);
                hit = true;
            }
        }
    }
    // Test Wedge 1 (Coral facet): closest to bisector b1
    if (!hit) {
        float2 cand = p - shift1;
        float2 rel = cand - c;
        float d10 = dot(rel, b1 - b0);
        float d12 = dot(rel, b1 - b2);
        if (d10 > 0.0 && d12 >= 0.0) {
            float2 uv = toWindowUV(u, cand);
            if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
                src = cand;
                cutDistPx = min(d10, d12) / 1.7320508;
                tint = float3(1.00, 0.44, 0.30);
                hit = true;
            }
        }
    }
    // Test Wedge 2 (Gold facet): closest to bisector b2
    if (!hit) {
        float2 cand = p - shift2;
        float2 rel = cand - c;
        float d20 = dot(rel, b2 - b0);
        float d21 = dot(rel, b2 - b1);
        if (d20 > 0.0 && d21 > 0.0) {
            float2 uv = toWindowUV(u, cand);
            if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
                src = cand;
                cutDistPx = min(d20, d21) / 1.7320508;
                tint = float3(0.96, 0.78, 0.38);
                hit = true;
            }
        }
    }

    if (!hit) return float4(0.0);

    float4 col = sampleWindowSharp(tex, u, src);
    if (col.a <= 0.001) return float4(0.0);

    float splitVis = smoothstep(0.0, 0.14, t);
    float cutPt = cutDistPx / s;

    // Gentle optical spectral wash across each glass facet + luminous crystal bevel along cut lines.
    col.rgb = mix(col.rgb, col.rgb * mix(float3(1.0), tint, 0.45) + tint * 0.12 * col.a, 0.55 * E);
    float bevel = (1.0 - smoothstep(1.8, 3.2, cutPt)) * splitVis;
    col.rgb = mix(col.rgb, mix(tint, float3(1.0), 0.35) * col.a, bevel * 0.90);

    float edgeAA = mix(1.0, smoothstep(0.0, 0.65, cutPt), smoothstep(0.0, 0.05, t));
    float fade = 1.0 - smoothstep(0.66, 1.0, t);
    return col * edgeAA * fade;
}
