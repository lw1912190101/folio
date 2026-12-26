// @name Venetian
// @name.zh 百叶窗
// @author Folio
// @description Six broad architectural louvers pivot smoothly in a staggered wave until the window slices open into air.
// @description.zh 六扇宽百叶自上而下错落翻转收窄，像建筑百叶窗般利落隐入空气中。
// @duration 0.66
// @padding 24
// @events close, quit, minimize
// @param slats 6 3..15 1 Slats|叶片数量

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return float4(0.0);

    float N = clamp(round(u.params.x), 3.0, 15.0);
    float slot = uv.y * N;
    float idx = floor(slot);
    float fy = fract(slot) - 0.5;   // [-0.5, 0.5] within slat

    // Staggered top-to-bottom (or bottom-to-top by seed) louver rotation.
    float order = u.seed < 0.5 ? (idx / (N - 1.0)) : ((N - 1.0 - idx) / (N - 1.0));
    float lt = smoothstep(0.0, 0.66, t - order * 0.30);
    float theta = (PI * 0.5) * lt;
    float cT = cos(theta);
    float sT = sin(theta);

    // Projected vertical half-thickness of this rotating slat (in slat units).
    float halfH = 0.5 * cT;
    if (halfH <= 0.004 || abs(fy) > halfH) return float4(0.0);

    // Inverse-map Y back onto the full height of slat `idx`, keeping rounded window corners intact.
    float localY = fy / max(cT, 0.005); // [-0.5, 0.5]
    float srcV = (idx + 0.5 + localY) / N;
    float4 col = sampleWindowUVSharp(tex, float2(uv.x, srcV));
    if (col.a <= 0.001) return float4(0.0);

    // Crisp 3D louver shading: top edge catches warm light, lower half falls into architectural shade.
    float shade = 1.0 - sT * (0.28 + 0.24 * localY);
    col.rgb *= clamp(shade, 0.45, 1.08);

    // Subtle specular slat lip along the rotating top edge.
    float lip = (1.0 - smoothstep(0.0, 0.14, (halfH - abs(fy)) / max(halfH, 0.01))) * sT;
    col.rgb = mix(col.rgb, float3(0.98, 0.94, 0.86) * col.a, lip * 0.38);

    // Anti-aliased slat edge & clean final fade.
    float slatPx = u.win.w / N;
    float edgeAA = smoothstep(0.0, 1.1 / max(slatPx, 1.0), halfH - abs(fy));
    float fade = 1.0 - smoothstep(0.84, 1.0, lt);
    return col * mix(1.0, edgeAA, smoothstep(0.0, 0.05, lt)) * fade;
}
