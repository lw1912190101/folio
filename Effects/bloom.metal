// @name Soft Bloom
// @name.zh 光晕绽放
// @author Folio
// @description A serene iridescent aura blooms around the new window and settles softly.
// @description.zh 一圈柔和的虹彩光晕在刚打开的窗口边缘轻盈绽放后静谧散去。
// @duration 0.85
// @padding 100
// @events open
// @param intensity 1 0.25..2 0.05 Glow intensity|光晕强度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float sd = windowSDF(u, p);
    if (sd > 92.0 * s || sd < -28.0 * s) return float4(0.0);

    float2 c = windowCenter(u);
    float2 d = p - c;
    float angle = atan2(d.y, d.x);

    // Smooth breathing bloom envelope.
    float rise = easeOutCubic(remap01(t, 0.0, 0.24));
    float fall = 1.0 - easeInOutQuad(remap01(t, 0.28, 1.0));
    float env = rise * fall;

    // Gentle expanding outer aura + crisp glass rim.
    float spread = (16.0 + 30.0 * easeOutQuad(t)) * s;
    float outer = sd > 0.0 ? exp(-sd / spread) * 0.58 + exp(-sd / (spread * 2.2)) * 0.20 : 0.0;
    float rim = exp(-abs(sd) / (1.5 * s)) * 0.95;
    float inner = sd < 0.0 ? exp(sd / (10.0 * s)) * 0.16 : 0.0;

    // Subtle iridescent hue rotation grounded in the system accent color.
    float3 prism = palette(angle / TAU + t * 0.35 + u.seed,
                           float3(0.68, 0.72, 0.84),
                           float3(0.24, 0.22, 0.28),
                           float3(1.0, 1.0, 1.0),
                           float3(0.0, 0.22, 0.45));
    float3 tint = mix(u.accent.rgb * 1.1 + 0.08, prism, 0.42);
    float3 glow = tint * (outer + inner) + mix(tint, float3(1.0), 0.45) * rim;

    float intensity = u.params.x * env * canvasEdgeFade(u, p, 20.0 * s);
    float alpha = clamp((outer * 0.30 + rim * 0.22) * intensity, 0.0, 0.55);
    return float4(glow * intensity, alpha);
}
