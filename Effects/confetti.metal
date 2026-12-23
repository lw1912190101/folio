// @name Confetti
// @name.zh 彩纸礼花
// @author Folio
// @description Colorful paper and sequins lift from across the window, tumble and drift down.
// @description.zh 窗口淡去，缤纷彩纸与亮片从各处跃起，翻转飘落。
// @duration 1.4
// @padding 280
// @events close, quit, minimize

constant float3 confetti_colors[8] = {
    float3(1.00, 0.30, 0.38), float3(1.00, 0.78, 0.18), float3(0.28, 0.84, 0.46),
    float3(0.24, 0.58, 1.00), float3(0.70, 0.40, 1.00), float3(1.00, 0.50, 0.78),
    float3(0.18, 0.86, 0.92), float3(1.00, 0.58, 0.20)
};

// One confetti piece at offset d from its center. Returns premultiplied color.
float4 confetti_piece(float2 d, float Tp, float3 r, int ci) {
    float size = mix(6.0, 11.5, r.x);
    if (dot(d, d) > size * size * 1.3) return float4(0.0);
    d = rot(-(r.y * TAU + (r.z - 0.5) * 24.0 * Tp)) * d;
    float flip = cos(Tp * mix(7.0, 16.0, r.z) + r.x * TAU);
    float cov;
    if (r.y < 0.2) {
        float2 e = d / float2(max(abs(flip), 0.15), 1.0);           // round sequin
        cov = 1.0 - smoothstep(-0.6, 0.6, length(e) - size * 0.55);
    } else {
        float2 hs = float2(size * 0.95, size * 0.42 * max(abs(flip), 0.07));
        cov = 1.0 - smoothstep(-0.6, 0.6, sdBox(d, hs));
    }
    if (cov <= 0.0) return float4(0.0);
    float3 col = confetti_colors[ci & 7];
    col *= flip > 0.0 ? 0.78 + 0.22 * flip : 0.58 + 0.22 * -flip;   // two-tone paper
    float af = abs(flip);
    float af2 = af * af;
    float af4 = af2 * af2;
    float af8 = af4 * af4;
    col += (af8 * af8) * 0.35;                                       // sheen when facing us (faster than pow)
    return premul(col, cov);
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    // Fade in place. Only the paper moves, with no change in window scale or tint.
    float4 col = float4(0.0);
    if (t < 0.18) col = sampleWindow(tex, u, p) * (1.0 - smoothstep(0.0, 0.18, t));
    if (t <= 0.035) return col;

    // Use the effect clock so changing playback speed preserves the trajectories.
    float age = (t - 0.035) * 1.4;
    float lift = 1.0 - exp(-3.4 * age);
    float fall = 425.0 * (age - lift / 3.4);
    float flutter = 16.0 * smoothstep(0.06, 0.55, age);
    float opacity = smoothstep(0.035, 0.12, t) * canvasEdgeFade(u, p, 42.0 * u.scale);

    // Three moving grids, each carrying 8 x 7 pieces. Invert the common motion
    // first, then visit only cells within the remaining jitter and paper radius.
    const int cols = 8, rows = 7;
    const float radius = 13.5;
    float2 cell = windowSize(u) / (u.scale * float2(cols, rows));
    float2 local = (p - u.win.xy) / u.scale;
    float2 jitter = float2(65.0, 72.0) * lift;
    float2 reach = jitter + float2(flutter, 0.0) + radius;
    float wind = (u.seed - 0.5) * 52.0;
    for (int layer = 0; layer < 3; ++layer) {
        float2 velocity = float2(wind + (float(layer) - 1.0) * 109.0, -142.0 - 48.0 * float(layer));
        float2 q = local - velocity * lift - float2(0.0, fall);
        int2 lo = max(int2(0), int2(floor((q - reach) / cell)));
        int2 hi = min(int2(cols - 1, rows - 1), int2(floor((q + reach) / cell)));
        if (any(lo > hi)) continue;

        for (int y = lo.y; y <= hi.y; ++y) {
            for (int x = lo.x; x <= hi.x; ++x) {
                int i = (y * cols + x) * 3 + layer;
                float3 r = hash32(float2(float(i) + 0.5, u.seed * 91.3 + 3.0));
                float2 start = (float2(x, y) + 0.07 + 0.86 * r.xy) * cell;
                float2 drift = (fract(r.zx * float2(7.31, 13.17)) * 2.0 - 1.0) * jitter;
                float2 d = q - start - drift;
                if (abs(d.y) > radius || abs(d.x) > radius + flutter) continue;
                d.x -= sin(age * mix(5.0, 10.0, r.z) + r.x * TAU) * flutter;
                if (abs(d.x) > radius) continue;
                float life = 1.0 - smoothstep(0.51 + 0.30 * r.y, 1.0, t);
                col = over(confetti_piece(d, age, r, i) * (opacity * life), col);
            }
        }
    }
    return col;
}
