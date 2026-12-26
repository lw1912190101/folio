// @name Ink Wash
// @name.zh 水墨晕散
// @author Folio
// @description Three organic ink pools bloom and merge across the window with a wet mineral ink rim before evaporating.
// @description.zh 三团水墨在窗面自然晕开汇合，边缘凝结青黛积墨线后如宣纸雾气般消散。
// @duration 0.78
// @padding 32
// @events close, quit, minimize
// @param fiber 1 0..2 0.05 Paper texture|纸张纹理

static inline float ink_smin(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

static inline float ink_ellipse(float2 uv, float2 center, float2 radii) {
    return length((uv - center) / radii) - 1.0;
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return float4(0.0);

    float E = smoothstep(0.0, 1.0, t);
    float s = u.scale;

    // Three off-center ink bloom seeds paced steadily across the full animation (t = 0..0.95).
    float flip = u.seed < 0.5 ? 1.0 : -1.0;
    float2 c1 = float2(0.5 - 0.25 * flip, 0.34);
    float2 c2 = float2(0.5 + 0.27 * flip, 0.58);
    float2 c3 = float2(0.5 - 0.05 * flip, 0.74);

    float p1 = smoothstep(0.00, 0.92, t);
    float p2 = smoothstep(0.10, 0.96, t);
    float p3 = smoothstep(0.20, 1.00, t);
    float r1 = max(0.92 * p1 * p1 + 0.16 * p1, 0.0001);
    float r2 = max(0.88 * p2 * p2 + 0.15 * p2, 0.0001);
    float r3 = max(0.85 * p3 * p3 + 0.14 * p3, 0.0001);

    float d1 = ink_ellipse(uv, c1, float2(r1 * 1.15, r1 * 0.90));
    float d2 = ink_ellipse(uv, c2, float2(r2 * 1.00, r2 * 1.12));
    float d3 = ink_ellipse(uv, c3, float2(r3 * 1.25, r3 * 0.88));

    // Smooth union merges the three ink lobes organically.
    float d = ink_smin(ink_smin(d1, d2, 0.22), d3, 0.22);

    // Subtle xuan-paper fiber edge modulation (fades in smoothly from t=0).
    float fiber = (noise(p / (22.0 * s) + u.seed * 29.0) - 0.5) * 0.14 * u.params.x * smoothstep(0.0, 0.12, t);
    float e = d + fiber;

    if (e < -0.14) return float4(0.0);

    float4 orig = sampleWindow(tex, u, p);
    if (orig.a <= 0.001) return float4(0.0);
    if (e > 0.12) return orig;

    // Unwashed window stays outside e > 0; inside e < 0 fades smoothly to air.
    float keep = smoothstep(-0.025, 0.030, e);
    float4 col = orig * keep;

    // Wet mineral pine-ink pooling rim right along the active tide line (e near 0).
    float rimEnv = smoothstep(0.0, 0.10, t) * (1.0 - smoothstep(0.86, 1.0, t));
    float tideCoord = (e + 0.012) / 0.032;
    float tide = exp(-tideCoord * tideCoord) * rimEnv * orig.a;
    // Soft wet capillary bleed slightly inside the dissolving pool.
    float mist = smoothstep(-0.12, -0.01, e) * (1.0 - keep) * rimEnv * 0.42 * orig.a;

    float3 deepInk = float3(0.065, 0.145, 0.145);
    float3 mistInk = float3(0.145, 0.245, 0.240);

    // Slight paper bleed darkening just ahead of the tide.
    float dampen = smoothstep(0.10, 0.0, e) * keep * rimEnv;
    col.rgb = mix(col.rgb, col.rgb * float3(0.76, 0.82, 0.82), dampen * 0.55);

    col = over(premul(mistInk, mist), col);
    col = over(premul(deepInk, tide * 0.88), col);

    return col;
}
