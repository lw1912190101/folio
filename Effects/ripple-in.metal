// @name Arrival Ripple
// @name.zh 涟漪登场
// @author Folio
// @description Dual translucent energy rings ripple outward from the window perimeter as it appears.
// @description.zh 新窗口出现时，两圈通透的光能涟漪从边框向外柔和荡开。
// @duration 0.88
// @padding 120
// @events open
// @param radius 1 0.45..1.3 0.05 Ripple radius|涟漪半径

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float sd = windowSDF(u, p);
    if (sd > 110.0 * s || sd < -18.0 * s) return float4(0.0);

    // Primary expanding ring.
    float t1 = easeOutCubic(remap01(t, 0.0, 0.82));
    float env1 = remap01(t, 0.0, 0.08) * (1.0 - remap01(t, 0.18, 0.84));
    float d1 = abs(sd - t1 * 76.0 * s * u.params.x);
    float ring1 = (exp(-d1 / (2.0 * s)) * 0.95 + exp(-d1 / (12.0 * s)) * 0.35) * env1;

    // Secondary delayed ring.
    float t2 = easeOutCubic(remap01(t, 0.14, 0.96));
    float env2 = remap01(t, 0.14, 0.24) * (1.0 - remap01(t, 0.35, 0.98));
    float d2 = abs(sd - t2 * 64.0 * s * u.params.x);
    float ring2 = (exp(-d2 / (1.8 * s)) * 0.72 + exp(-d2 / (10.0 * s)) * 0.25) * env2;

    // Gentle crisp perimeter touch.
    float edgeEnv = sin(PI * remap01(t, 0.0, 0.55));
    float edge = exp(-abs(sd) / (1.6 * s)) * edgeEnv * 0.55;

    float3 primary = mix(u.accent.rgb, float3(1.0), 0.32);
    float3 secondary = mix(u.accent.rgb, float3(0.70, 0.92, 1.0), 0.45);
    float3 light = primary * (ring1 + edge) + secondary * ring2;
    float alpha = clamp((ring1 * 0.26 + ring2 * 0.22 + edge * 0.18), 0.0, 0.55);

    return float4(light, alpha) * canvasEdgeFade(u, p, 22.0 * s);
}
