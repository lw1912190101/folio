// @name Fireflies
// @name.zh 流萤初升
// @author Folio
// @description Gold and mint fireflies weave upward from the sill and wink out.
// @description.zh 金色与薄荷绿的流萤从窗沿轻轻升起，忽明忽暗地隐去。
// @duration 1.12
// @padding 48
// @events open
// @param density 1 0.55..1.6 0.05 Firefly density|流萤密度
// @param intensity 1 0.5..1.8 0.05 Glow intensity|亮光强度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);
    float2 size = windowSize(u) / u.scale;
    float2 q = (p - u.win.xy) / u.scale;
    q.y = size.y - q.y;
    float travel = min(size.y * 0.86, 290.0);
    if (q.y < -38.0 || q.y > travel + 38.0 || q.x < -32.0 || q.x > size.x + 32.0)
        return float4(0.0);

    float count = clamp(round(size.x / 38.0 * u.params.x), 3.0, 42.0);
    float pitch = size.x / count;
    float4 light = float4(0.0);
    // Two flights with independent timing. A 25 pt halo and 14 pt sway
    // bound the horizontal search even on narrow windows.
    int first = max(0, int(floor((q.x - 39.0) / pitch)));
    int last = min(int(count) - 1, int(floor((q.x + 39.0) / pitch)));
    for (int i = first; i <= last; ++i) {
        for (int j = 0; j < 2; ++j) {
            float3 r = hash32(float2(float(i) + 0.5, 31.0 * u.seed + 7.5 * float(j)));
            float phase = (t - 0.16 * float(j) - 0.18 * r.x) / 0.66;
            if (phase <= 0.0 || phase >= 1.0) continue;
            float y = -6.0 + travel * mix(0.42, 1.0, r.z) * (phase * (1.45 - 0.45 * phase));
            float dy = q.y - y;
            if (abs(dy) >= 25.0) continue;
            float x = (float(i) + r.y) * pitch + 14.0 * sin(phase * 5.2 + TAU * r.z);
            float2 d = float2(q.x - x, dy);
            float dist2 = dot(d, d);
            if (dist2 >= 625.0) continue;
            float pulse = 0.7 + 0.3 * cos(phase * 11.0 + r.y * TAU);
            float glow = exp(-dist2 * 0.009) * pulse * u.params.y;
            float core = 1.0 - smoothstep(0.5, 1.7 + 1.6 * pulse, sqrt(dist2));
            float3 tint = mix(float3(0.32, 1.0, 0.79), float3(1.0, 0.72, 0.21), step(0.32, r.x));
            float life = smoothstep(0.0, 0.20, phase) * (1.0 - smoothstep(0.42, 1.0, phase));
            float3 ember = mix(float3(0.04, 0.63, 0.49), float3(1.0, 0.47, 0.05), step(0.32, r.x));
            float4 spark = premul(mix(tint, ember, core), 0.86 * core + 0.12 * glow);
            spark.rgb += tint * glow * (0.36 - 0.20 * core);
            light = over(spark * life, light);
        }
    }
    return light * canvasEdgeFade(u, p, 12.0 * u.scale);
}
