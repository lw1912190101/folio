// @name Water Ripple
// @name.zh 水波消散
// @author Folio
// @description Concentric liquid ripples radiate from the click point, refracting and dissolving the window like water.
// @description.zh 从点击处荡开层层液态涟漪，折射波光并将窗口如水面般柔和消散。
// @duration 0.92
// @padding 110
// @events close, quit, minimize
// @exit hybrid
// @param intensity 1 0.25..2 0.05 Wave amplitude|水波振幅

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t >= 1.0) return float4(0.0);
    if (u.hasSnapshot && t <= 0.0) return sampleWindow(tex, u, p);

    float2 W = windowSize(u);
    float2 origin = clamp(u.cursor, u.win.xy + 8.0 * s, u.win.xy + W - 8.0 * s);
    float maxR = length(max(abs(u.win.xy - origin), abs(u.win.xy + W - origin))) + 40.0 * s;

    float2 d = p - origin;
    float r = length(d);
    float3 sheenCol = mix(float3(0.85, 0.96, 1.0), u.accent.rgb, 0.35);
    if (!u.hasSnapshot) {
        // Three raised crests with a soft silver trailing edge. The first
        // ring starts around the click, independent of any former content.
        float reach = mix(25.0, maxR / s, easeOutQuad(t));
        float distance = reach - r / s;
        if (distance < -32.0 || distance > 172.0) return float4(0.0);
        float k = 33.0 + 25.0 * t;
        float a = exp(-abs(distance) / 2.8) + 0.28 * exp(-abs(distance) / 11.0)
                + 0.65 * exp(-abs(distance - k) / 2.1) + 0.36 * exp(-abs(distance - 2.0 * k) / 1.8);
        a *= (1.0 - smoothstep(0.46, 1.0, t)) * canvasEdgeFade(u, p, 24.0 * s);
        return premul(sheenCol, clamp(a * 0.83 * u.params.x, 0.0, 1.0));
    }
    float2 dir = r > 0.001 ? d / r : float2(1.0, 0.0);

    // Expanding liquid wavefront.
    float front = maxR * easeOutQuad(remap01(t, 0.0, 0.85));
    float behind = front - r;                         // > 0 once wavefront passed this pixel
    float waveEnv = smoothstep(-24.0 * s, 18.0 * s, behind)
                  * exp(-max(behind, 0.0) / (220.0 * s))
                  * (1.0 - remap01(t, 0.72, 1.0));

    // Multi-harmonic concentric liquid ripple.
    float k = 0.058 / s;
    float phase = r * k - (t * 0.92) * 16.5;
    float ripple = sin(phase) + 0.35 * sin(phase * 1.9 + 1.2);
    float slope = cos(phase) + 0.66 * cos(phase * 1.9 + 1.2);

    float amp = 22.0 * s * u.params.x * waveEnv * remap01(t, 0.0, 0.08);
    float2 refr = dir * (ripple * amp);
    // Subtle chromatic dispersion along strong crests.
    float disp = 3.2 * s * waveEnv * abs(slope);
    float4 cr = sampleWindow(tex, u, p + refr + dir * disp);
    float4 cg = sampleWindow(tex, u, p + refr);
    float4 cb = sampleWindow(tex, u, p + refr - dir * disp);
    float a = max(cg.a, max(cr.a, cb.a));
    float4 col = float4(cr.r, cg.g, cb.b, a);

    // Specular water shimmer on wave crests.
    float caustic = pow(max(slope, 0.0), 4.0) * waveEnv * 0.42;
    col.rgb += sheenCol * caustic * col.a;

    // Dissolve smoothly behind the wavefront from the impact point outward.
    float dissolveT = remap01(behind, 40.0 * s, maxR * 0.72 + 120.0 * s);
    float localFade = 1.0 - easeInOutQuad(dissolveT);
    float globalFade = 1.0 - easeInCubic(remap01(t, 0.68, 1.0));
    col *= localFade * globalFade;

    // Delicate expanding surface ring highlight.
    float ringD = abs(r - front);
    float ring = exp(-ringD / (5.5 * s)) * sin(PI * remap01(t, 0.02, 0.88)) * 0.45 * (0.25 + 0.75 * col.a);
    float4 glow = float4(sheenCol * ring, ring * 0.25);

    return over(glow, col) * canvasEdgeFade(u, p, 24.0 * s);
}
