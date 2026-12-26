// @name Horizon
// @name.zh 晨光开幕
// @author Folio
// @description Twin mirrored luminous bands part smoothly upward and downward from the midline, unveiling the new window.
// @description.zh 两道对称柔光幕带自窗口水平中线向上下优雅分开，中心始终透亮，如晨光开幕。
// @duration 0.58
// @padding 12
// @events open
// @param width 1 0.4..2 0.05 Light band width|光幕宽度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float s = u.scale;
    float winSD = windowSDF(u, p);
    if (winSD > 1.5 * s) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    float yAbs = abs(uv.y - 0.5); // 0 at horizontal midline, 0.5 at top & bottom window edges

    // Mirrored twin bands part gracefully across the full duration from midline (0.04) to borders (0.54).
    float E = smoothstep(0.0, 1.0, t);
    float bandPos = mix(0.04, 0.54, E);
    float bandHalf = 0.068;

    float dy = (yAbs - bandPos) / u.params.x;
    if (abs(dy) > bandHalf * 2.2) return float4(0.0);

    float winMask = 1.0 - smoothstep(-0.75 * s, 0.75 * s, winSD);
    if (winMask <= 0.001) return float4(0.0);

    float env = sin(PI * t);
    float dCore = dy / 0.018;
    float core = exp(-dCore * dCore);
    float veil = exp(-(dy / bandHalf) * (dy / bandHalf)) * smoothstep(-0.025, 0.02, dy);

    float xArch = 0.76 + 0.24 * sin(PI * clamp(uv.x, 0.0, 1.0));

    float3 teal = float3(0.12, 0.52, 0.48);
    float3 gold = float3(0.98, 0.82, 0.42);
    float3 rgb = mix(teal, gold, clamp(core * 1.15, 0.0, 1.0));

    float alpha = clamp((veil * 0.36 + core * 0.62) * env * xArch * winMask, 0.0, 0.78);
    if (alpha <= 0.0005) return float4(0.0);

    return premul(rgb, alpha);
}
