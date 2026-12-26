// @name Neon Scan
// @name.zh 霓虹扫描
// @author Folio
// @description A crisp futuristic laser line scans down the newly opened window while tracing its border.
// @description.zh 一道利落的未来感激光线自上而下扫过新窗口，同时勾勒出霓虹边框。
// @duration 0.78
// @padding 70
// @events open
// @param width 1 0.4..2.5 0.05 Beam width|扫描光束宽度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float sd = windowSDF(u, p);
    if (sd > 60.0 * s) return float4(0.0);

    float inside = 1.0 - smoothstep(-1.0 * s, 1.0 * s, sd);
    float2 W = windowSize(u);

    // Top-to-bottom scanline sweep.
    float sweepT = easeInOutCubic(remap01(t, 0.04, 0.80));
    float scanY = u.win.y + mix(-0.04 * W.y, 1.04 * W.y, sweepT);
    float dy = p.y - scanY;

    float scanEnv = sin(PI * remap01(t, 0.04, 0.84));
    // Razor-sharp bright core + upward trailing energy wake.
    float core = exp(-abs(dy) / (2.0 * s * u.params.x)) * 1.15;
    float trail = (dy < 0.0) ? exp(dy / (52.0 * s)) * 0.26 : exp(-dy / (8.0 * s)) * 0.18;
    // Subtle precision micro-grid inside the trailing wake.
    float2 gridF = abs(fract((p - u.win.xy) / (18.0 * s)) - 0.5);
    float gridLine = 1.0 - smoothstep(0.42, 0.50, max(gridF.x, gridF.y));
    float beam = (core + trail * (0.85 + 0.45 * gridLine)) * scanEnv * inside;

    // Illuminated neon perimeter that lights up as the beam passes.
    float borderPulse = smoothstep(0.0, 0.14, t) * (1.0 - smoothstep(0.55, 1.0, t));
    float passed = 1.0 - smoothstep(-12.0 * s, 28.0 * s, dy);
    float rim = exp(-abs(sd) / (1.4 * s)) * 0.95;
    float outer = sd > 0.0 ? exp(-sd / (14.0 * s)) * 0.42 : 0.0;
    float borderGlow = (rim + outer) * borderPulse * (0.35 + 0.65 * passed);

    float3 neon = mix(float3(0.22, 0.88, 1.0), clamp(u.accent.rgb * 1.2 + 0.1, 0.0, 1.0), 0.55);
    float3 light = mix(neon, float3(1.0), 0.65) * core * scanEnv * inside
                 + neon * (trail * scanEnv * inside + borderGlow);
    float alpha = clamp((beam * 0.14 + borderGlow * 0.24), 0.0, 0.55);
    return float4(light, alpha) * canvasEdgeFade(u, p, 16.0 * s);
}
