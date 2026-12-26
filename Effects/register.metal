// @name Register
// @name.zh 套准
// @author Folio
// @description Two coral and pine-teal plate outlines snap into crisp registration with corner crop marks.
// @description.zh 珊瑚朱与松针青双色印刷版线相向套准归位，四角辅以精致裁切角标。
// @duration 0.56
// @padding 20
// @events open
// @param distance 1 0.25..2 0.05 Starting offset|初始错位

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 c = windowCenter(u);
    float2 hs = u.win.zw * 0.5;
    float2 q = abs(p - c);

    // Fast outer reject using expanded rectangle (+15 pt) so square corner crop marks are never clipped by rounded SDF.
    if (q.x > hs.x + 15.0 * s || q.y > hs.y + 15.0 * s) return float4(0.0);
    // Fast deep-interior reject.
    if (windowSDF(u, p) < -14.0 * s) return float4(0.0);

    // Two offset plate outlines snapping cleanly into registration.
    float snap = 1.0 - smoothstep(0.12, 0.78, t);
    float2 delta = float2(8.0, 3.0) * s * snap * u.params.x;

    float dCoral = abs(windowSDF(u, p - delta)) / s;
    float dTeal  = abs(windowSDF(u, p + delta)) / s;

    float covCoral = 1.0 - smoothstep(1.35, 2.05, dCoral);
    float covTeal  = 1.0 - smoothstep(1.35, 2.05, dTeal);

    // Corner registration crop marks extending from 2 pt to 12 pt outside the four corners.
    float dTickH = sdSegment(q, float2(hs.x + 2.0 * s, hs.y), float2(hs.x + 12.0 * s, hs.y)) / s;
    float dTickV = sdSegment(q, float2(hs.x, hs.y + 2.0 * s), float2(hs.x, hs.y + 12.0 * s)) / s;
    float covMark = 1.0 - smoothstep(1.35, 2.05, min(dTickH, dTickV));

    // Max coverage avoids alpha stacking when plates coincide; whole-canvas mean alpha stays tiny (< 0.04).
    float cov = max(covCoral, max(covTeal, covMark));
    if (cov <= 0.001) return float4(0.0);

    float3 coral = float3(1.000, 0.384, 0.243);
    float3 teal  = float3(0.165, 0.690, 0.635);
    float3 ivory = float3(1.000, 0.945, 0.839);

    float wSum = covCoral + covTeal + covMark + 1e-5;
    float3 rgb = (coral * covCoral + teal * covTeal + ivory * covMark) / wSum;
    rgb = mix(rgb, ivory, 0.55 * min(covCoral, covTeal));

    float alpha = 0.76 * sin(PI * t) * cov;
    return premul(rgb, alpha);
}
