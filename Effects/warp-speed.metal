// @name Warp Drive
// @name.zh 跃迁拉伸
// @author Folio
// @description Stretches into luminous chromatic light-speed streaks and snaps out in a star flash.
// @description.zh 窗口加速拉伸成绚丽的色散光速拖尾，随后在一道星芒闪光中瞬间跃迁消失。
// @duration 0.64
// @padding 220
// @events close, quit, minimize
// @param stretch 1 0.5..1.6 0.05 Stretch|拉伸幅度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 c = windowCenter(u);
    float2 W = windowSize(u);

    // Subtle anticipation compression, then rapid horizontal hyperspace stretch.
    float charge = sin(PI * remap01(t, 0.0, 0.24));
    float warp = easeInExpo(remap01(t, 0.14, 0.82));
    float collapse = easeInCubic(remap01(t, 0.48, 0.86));

    // Direction flips occasionally based on seed (horizontal or subtle diagonal).
    float ang = (fract(u.seed * 5.3) < 0.72) ? 0.0 : (u.seed < 0.86 ? 0.22 : -0.22);
    float2 d = rot(-ang) * (p - c);

    float sx = 1.0 - 0.06 * charge + 3.4 * warp * u.params.x;
    float sy = max(1.0 + 0.03 * charge - 0.96 * collapse, 0.015);
    float2 q = float2(d.x / sx, d.y / sy);

    // 3-tap chromatic warp smear along the jump axis.
    float streak = (14.0 + 75.0 * warp) * s * remap01(t, 0.12, 0.45);
    float2 p0 = c + rot(ang) * q;
    float2 pR = c + rot(ang) * (q + float2(streak / sx, 0.0));
    float2 pB = c + rot(ang) * (q - float2(streak / sx, 0.0));

    float4 cr = sampleWindow(tex, u, pR);
    float4 cg = sampleWindow(tex, u, p0);
    float4 cb = sampleWindow(tex, u, pB);
    float4 col = float4(cr.r, cg.g, cb.b, max(cg.a, max(cr.a, cb.a)));

    // Heat into electric cyan-white plasma as velocity peaks.
    float3 plasma = mix(float3(0.42, 0.82, 1.0), u.accent.rgb, 0.45);
    float energy = remap01(t, 0.22, 0.72);
    col.rgb = mix(col.rgb, mix(plasma, float3(1.0), energy * 0.7) * col.a, energy * 0.75);

    // Fade stretched body out cleanly before the final flash finishes.
    float bodyFade = 1.0 - easeInQuad(remap01(t, 0.56, 0.88));
    col *= bodyFade;

    // Crisp hyperspace star-flash along the warp horizon.
    float flashEnv = remap01(t, 0.45, 0.70) * (1.0 - easeOutQuad(remap01(t, 0.70, 1.0)));
    float beamX = exp(-abs(d.x) / (max(W.x * 0.55 * (1.0 - 0.7 * remap01(t, 0.65, 1.0)), 18.0 * s)));
    float beamY = exp(-abs(d.y) / (2.6 * s)) * 1.15 + exp(-abs(d.y) / (18.0 * s)) * 0.35;
    float core = exp(-length(d) / (18.0 * s)) * 1.3;
    float I = (beamX * beamY + core) * flashEnv;
    float3 flashCol = mix(plasma, float3(1.0), 0.58);
    float4 flash = float4(flashCol * I, clamp(I * 0.38, 0.0, 0.85));

    return over(flash, col) * canvasEdgeFade(u, p, 36.0 * s);
}
