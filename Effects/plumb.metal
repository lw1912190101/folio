// @name Plumb
// @name.zh 铅垂
// @author Folio
// @description Draws the window horizontally into a weighted vertical plumb line with a crisp amber-gold filament.
// @description.zh 将窗口横向收束成一道琥珀金铅垂细线，随后自然垂落消散。
// @duration 0.56
// @padding 120
// @events close, quit, minimize
// @param gravity 1 0..1.4 0.05 Drop distance|下坠距离

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float E = smoothstep(0.0, 1.0, t);
    float2 c = windowCenter(u);
    float2 q = p - c;

    // Forward: x' = x * (1 - 0.96*E), y' = y + 96*E^2 pt.
    float sx = 1.0 - 0.96 * E;
    float srcY = q.y - 96.0 * s * E * E * u.params.x;
    float srcX = q.x / sx;

    float halfH = u.win.w * 0.5;
    float4 col = float4(0.0);
    if (abs(srcX) <= u.win.z * 0.5 + 1.0 * s && abs(srcY) <= halfH + 1.0 * s) {
        col = sampleWindow(tex, u, c + float2(srcX, srcY));
        float edgeNorm = clamp(abs(srcX) / max(u.win.z * 0.5, 1.0), 0.0, 1.0);
        col.rgb *= 1.0 - 0.24 * E * edgeNorm * edgeNorm;
    }

    // Layered premultiplied plumb filament (deep amber base + bright warm gold core) so it reads crisply on white windows too.
    float xPt = abs(q.x) / s;
    float yMask = smoothstep(halfH + 2.0 * s, halfH - 8.0 * s, abs(srcY));
    if (yMask > 0.001 && xPt < 4.5) {
        float pulse = sin(PI * t) * smoothstep(0.04, 0.35, E) * yMask;
        float baseA = 0.82 * (1.0 - smoothstep(2.7, 3.7, xPt)) * pulse;
        float coreA = 0.95 * (1.0 - smoothstep(1.1, 1.8, xPt)) * pulse;
        col = over(premul(float3(0.48, 0.23, 0.07), baseA), col);
        col = over(premul(float3(1.00, 0.89, 0.62), coreA), col);
    }

    // Fade both the compressed ribbon and the plumb filament over the final 20%.
    float fade = 1.0 - smoothstep(0.80, 1.0, t);
    return col * fade * canvasEdgeFade(u, p, 14.0 * s);
}
