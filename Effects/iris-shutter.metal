// @name Aperture
// @name.zh 光圈闭合
// @author Folio
// @description Six mechanical camera shutter blades iris smoothly inward over the upright window before snapping shut.
// @description.zh 六片精密机械相机光圈叶片从四周平滑向内收拢闭合，窗内画面保持端正。
// @duration 0.58
// @padding 16
// @events close, quit, minimize
// @param twist 1 0..2 0.05 Blade rotation|叶片转角

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float winSD = windowSDF(u, p);
    if (winSD > 2.0 * s) return float4(0.0);

    float2 c = windowCenter(u);
    float2 q = p - c;
    float maxR = 0.5 * length(u.win.zw) * 1.06;

    // Smooth iris closure from t=0..0.76, crisp hold & fade out over 0.74..1.0.
    float closeE = easeInOutCubic(remap01(t, 0.0, 0.76));
    float apertureR = maxR * (1.0 - closeE);
    float fade = 1.0 - smoothstep(0.74, 1.0, t);

    // Subtle 15° mechanical rotation of the 3 opposing hexagonal blade normal pairs.
    float rotAng = 0.26 * u.params.x * closeE * (u.seed < 0.5 ? 1.0 : -1.0);
    float2 qr = rot(rotAng) * q;

    const float2 n0 = float2(0.0, 1.0);
    const float2 n1 = float2(0.8660254, 0.5);
    const float2 n2 = float2(0.8660254, -0.5);

    float d0 = abs(dot(qr, n0));
    float d1 = abs(dot(qr, n1));
    float d2 = abs(dot(qr, n2));
    float hexDist = max(d0, max(d1, d2)); // distance to hexagonal opening center
    float sdHex = hexDist - apertureR;    // < 0 inside open iris, > 0 covered by shutter blades

    float winMask = 1.0 - smoothstep(-0.75 * s, 0.75 * s, winSD);
    if (winMask <= 0.001) return float4(0.0);

    // Inside the shrinking hexagonal aperture: upright untouched window (zero twist!).
    float4 col = float4(0.0);
    if (sdHex < 1.5 * s) {
        col = sampleWindow(tex, u, p);
        // Subtle inner iris cast shadow right inside the closing hexagon rim.
        float innerShadow = exp(-max(-sdHex, 0.0) / (10.0 * s)) * smoothstep(0.0, 0.14, closeE);
        col.rgb *= 1.0 - 0.30 * innerShadow;
    }

    // Outside the hexagonal opening (within window rounded rect): 6 anodized titanium shutter blades.
    float bladeCov = smoothstep(-0.8 * s, 0.8 * s, sdHex) * winMask;
    if (bladeCov > 0.001) {
        // Identify which of the 6 blade sectors this pixel belongs to for subtle tonal variation.
        float ang = atan2(qr.y, qr.x);
        float sector = floor(fract((ang + PI) / TAU) * 6.0);
        float sectorTone = 0.88 + 0.16 * fract(sector * 0.37);

        // Compute distance to the 6 blade overlap seams extending outward from the hex vertices.
        float seamDist = 1e6;
        for (int k = 0; k < 6; k++) {
            float a = float(k) * (PI / 3.0);
            float2 vDir = float2(cos(a), sin(a));          // hex vertex ray
            float2 sDir = float2(-sin(a + 0.52), cos(a + 0.52)); // slanted blade overlap seam
            float2 vPos = vDir * (apertureR * 1.1547);     // vertex radius = R / cos(30°)
            float2 rel = qr - vPos;
            float proj = max(dot(rel, sDir), 0.0);
            seamDist = min(seamDist, length(rel - sDir * proj));
        }

        float3 steelBase = float3(0.115, 0.155, 0.175) * sectorTone;
        float seamDark = 1.0 - smoothstep(0.6 * s, 2.0 * s, seamDist);
        float seamSpec = 1.0 - smoothstep(1.2 * s, 2.8 * s, abs(seamDist - 2.0 * s));
        float3 bladeRGB = steelBase * (1.0 - 0.45 * seamDark) + float3(0.28, 0.34, 0.36) * seamSpec * 0.38;

        // Crisp warm brass-ivory aperture rim catching light along the hex opening.
        float rim = exp(-abs(sdHex) / (1.8 * s)) * smoothstep(0.0, 0.10, closeE);
        bladeRGB += float3(0.95, 0.86, 0.68) * rim * 0.45;

        col = over(premul(bladeRGB, bladeCov * 0.96), col);
    }

    // Brief optical pinpoint glint right as the iris finishes closing.
    float dtSnap = (t - 0.75) / 0.055;
    float snap = exp(-dtSnap * dtSnap) * exp(-length(q) / (14.0 * s));
    col.rgb += float3(1.0, 0.94, 0.80) * snap * 0.65 * winMask;
    col.a = clamp(col.a + snap * 0.35 * winMask, 0.0, 1.0);

    return col * fade;
}
