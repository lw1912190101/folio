// @name Confetti
// @name.zh 彩纸礼花
// @author Folio
// @description Colorful paper and sequins lift from across the window, tumble and drift down.
// @description.zh 缤纷彩纸与亮片从窗口原位跃起，翻转飘落。
// @duration 1.4
// @padding 280
// @events close, quit, minimize
// @exit independent
// @param particles 168 63..210 21 Paper pieces|彩纸数量
// @param gravity 1 0.35..1.65 0.05 Gravity|重力
// @param saturation 1 0..1.6 0.05 Color saturation|色彩饱和度
// @param wind 0 -1..1 0.05 Wind · left to right|风向与风力（左 → 右）

constant float3 confetti_colors[8] = {
    float3(1.00, 0.30, 0.38), float3(1.00, 0.78, 0.18), float3(0.28, 0.84, 0.46),
    float3(0.24, 0.58, 1.00), float3(0.70, 0.40, 1.00), float3(1.00, 0.50, 0.78),
    float3(0.18, 0.86, 0.92), float3(1.00, 0.58, 0.20)
};

// One confetti piece at offset d from its center. Returns premultiplied color.
float4 confetti_piece(float2 d, float Tp, float3 r, int ci, float saturation) {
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
    if (saturation != 1.0) col = saturate(mix(float3(luminance(col)), col, saturation));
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
    if (t >= 1.0) return float4(0.0);
    float4 col = float4(0.0);

    // Paper is already visible on the first presentation. The effect clock
    // keeps every trajectory identical when the user changes playback speed.
    float age = t * 1.4;
    float lift = 1.0 - exp(-3.4 * age);
    float fall = 425.0 * (age - lift / 3.4) * u.params.y;
    float flutter = 16.0 * smoothstep(0.06, 0.55, age);
    float opacity = (0.72 + 0.28 * smoothstep(0.0, 0.055, t)) * canvasEdgeFade(u, p, 42.0 * u.scale);

    // Three moving grids, each carrying up to 10 x 7 pieces. Invert the common motion
    // first, then visit only cells within the remaining jitter and paper radius.
    int cols = clamp(int(round(u.params.x / 21.0)), 3, 10);
    const int rows = 7;
    const float radius = 13.5;
    float2 cell = windowSize(u) / (u.scale * float2(cols, rows));
    float2 local = (p - u.win.xy) / u.scale;
    float2 jitter = float2(65.0, 72.0) * lift;
    float2 reach = jitter + float2(flutter, 0.0) + radius;
    float wind = (u.seed - 0.5) * 52.0 + u.params.w * 130.0;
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
                col = over(confetti_piece(d, age, r, i, u.params.z) * (opacity * life), col);
            }
        }
    }
    return col;
}
