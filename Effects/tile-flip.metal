// @name Tile Flip
// @name.zh 瓷砖翻转
// @author Folio
// @description A 4×3 architectural tile grid flips across a diagonal wave, revealing warm matte backs before fading out.
// @description.zh 4×3 规整网格沿对角波次依次原地翻转，露出暖象牙哑光背面后渐隐。
// @duration 0.72
// @padding 16
// @events close, quit, minimize
// @param gap 1 0..3 0.1 Tile gap|瓷砖间距

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return float4(0.0);

    const float2 grid = float2(4.0, 3.0);
    float2 cellF = uv * grid;
    float2 cid = floor(cellF);
    float2 local = fract(cellF) - 0.5; // [-0.5, 0.5] inside this tile (zero neighbor search!)

    // Diagonal wave index (0..5) across the 4×3 tiles, reversible by seed.
    float diag = u.seed < 0.5 ? (cid.x + cid.y) : ((grid.x - 1.0 - cid.x) + cid.y);
    float delay = diag * 0.082;
    float lt = smoothstep(0.0, 0.56, t - delay);
    if (lt >= 1.0) return float4(0.0);

    float theta = PI * lt;
    float cT = cos(theta);
    float sT = sin(theta);
    float projW = 0.5 * abs(cT);
    // Tiny tile grout inset grows cleanly as each tile starts turning.
    float inset = 0.03 * u.params.x * smoothstep(0.0, 0.14, lt);
    float halfW = max(projW - inset * abs(cT), 0.0);
    float halfH = 0.5 - inset;

    if (halfW < 0.004 || abs(local.x) > halfW || abs(local.y) > halfH) return float4(0.0);

    // Inverse-map horizontal coordinate across the flipping tile.
    float srcLocalX = local.x / max(abs(cT), 0.005);
    if (theta > PI * 0.5) srcLocalX = -srcLocalX;
    float2 srcUV = (cid + 0.5 + float2(srcLocalX, local.y)) / grid;

    float2 tilePx = u.win.zw / grid;
    float edgeAA = smoothstep(0.0, 1.2 / max(tilePx.x, 1.0), halfW - abs(local.x))
                 * smoothstep(0.0, 1.2 / max(tilePx.y, 1.0), halfH - abs(local.y));
    edgeAA = mix(1.0, edgeAA, smoothstep(0.0, 0.04, lt));

    // Preserve rounded outer window silhouette using windowSDF on source point.
    float4 col;
    if (theta <= PI * 0.5) {
        // First half: front window face foreshortening with crisp directional flip shading.
        col = sampleWindowUVSharp(tex, srcUV);
        if (col.a <= 0.001) return float4(0.0);
        float shade = 1.0 - 0.30 * sT * (0.5 + srcLocalX);
        col.rgb *= clamp(shade, 0.55, 1.08);
    } else {
        // Second half: warm architectural matte back-face (zero texture sample!) respecting window rounded corners.
        float winSD = windowSDF(u, fromWindowUV(u, srcUV));
        float winAlpha = 1.0 - smoothstep(-0.75 * u.scale, 0.75 * u.scale, winSD);
        if (winAlpha <= 0.001) return float4(0.0);
        // Alternate subtly between warm ivory and pine-slate craft backs for geometric depth.
        float alt = fract((cid.x + cid.y) * 0.5);
        float3 backCol = alt < 0.25 ? float3(0.95, 0.90, 0.80) : float3(0.14, 0.30, 0.29);
        float shade = 0.76 + 0.24 * abs(cT);
        col = premul(backCol * shade, winAlpha);
    }

    // Fade cleanly during the second half of each tile's flip.
    float fade = 1.0 - smoothstep(0.55, 1.0, lt);
    return col * edgeAA * fade;
}
