// @name Selvedge
// @name.zh 布边
// @author Folio
// @description Unravels the window weft by weft into staggered woven threads.
// @description.zh 像织物抽纬般逐行退线，拉出参差律动的长短线头。
// @duration 0.68
// @padding 48
// @events close, quit, minimize
// @param rowHeight 5 3..12 0.25 Thread width|纱线宽度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float E = smoothstep(0.0, 1.0, t);
    float2 loc = p - u.win.xy;
    float W = u.win.z;
    float H = u.win.w;

    if (loc.x < 0.0 || loc.y < 0.0 || loc.y >= H) return float4(0.0);

    // 5 pt weft rows so individual woven yarns read crisply at both Retina and thumbnail scales.
    float rowH = u.params.x * s;
    float i = floor(loc.y / rowH);
    float fy = fract(loc.y / rowH);

    // Staggered unraveling front with row-by-row organic irregularity.
    float wave = sin(PI * t);
    float rowRand = hash11(i + u.seed * 53.0);
    float stagger = (9.0 * sin(2.4 * i + u.seed * 11.0) + 5.0 * (rowRand - 0.5)) * s * wave;
    float xi = W * (1.0 - E) + stagger;

    // 24..32 pt per-row loose weft threads pulled right from the unraveling edge.
    float tailBase = (24.0 + 8.0 * hash11(i + u.seed * 17.0)) * s;
    float tailLen = tailBase * smoothstep(0.0, 0.12, t) * (1.0 - smoothstep(0.84, 1.0, t));
    if (loc.x > xi + tailLen) return float4(0.0);

    float endFade = 1.0 - smoothstep(0.88, 1.0, t);

    // Pulled loose thread tail to the right of xi.
    if (loc.x > xi) {
        float k = (loc.x - xi) / max(tailLen, 0.001);
        float srcX = clamp(xi - 1.5 * s, 0.0, W - 0.5);
        float4 col = sampleWindowSharp(tex, u, u.win.xy + float2(srcX, loc.y));
        if (col.a <= 0.001) return float4(0.0);

        float bend = sin(k * 4.5 + i * 1.9 + u.seed * 9.0) * 0.20 * k;
        float distFromCenter = abs((fy - 0.5) - bend);
        float halfThick = mix(0.42, 0.22, k);
        float threadMask = (1.0 - smoothstep(halfThick - 0.11, halfThick + 0.07, distFromCenter))
                         * (1.0 - smoothstep(0.72, 1.0, k));
        col.rgb *= 1.0 + 0.12 * (1.0 - k);
        return col * threadMask * endFade;
    }

    // Intact woven body to the left of xi.
    float4 col = sampleWindowSharp(tex, u, p);
    if (col.a <= 0.001) return float4(0.0);

    // Dark weft seam between rows, emerging smoothly as the cloth unravels.
    float distEdgePt = min(fy, 1.0 - fy) * u.params.x;
    float seam = 1.0 - smoothstep(0.25, 0.65, distEdgePt);
    float seamWeight = smoothstep(0.0, 0.16, t) * mix(0.32, 0.85, smoothstep(xi - 120.0 * s, xi, loc.x));
    col.rgb *= 1.0 - 0.34 * seam * seamWeight;

    // Soft tension highlight right at the active selvedge edge.
    float edgeGlow = exp(-max(xi - loc.x, 0.0) / (4.0 * s)) * wave;
    col.rgb += float3(1.0, 0.945, 0.84) * edgeGlow * 0.18 * col.a;

    return col * endFade;
}
