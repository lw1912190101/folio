// @name Bookfall
// @name.zh 书页落下
// @author Folio
// @description Hinges along the top edge and swings down into perspective like a heavy folio sheet.
// @description.zh 以上边为页脊向下沉落并透视收窄，如一页厚纸合入书中。
// @duration 0.62
// @padding 80
// @events close, quit, minimize
// @param gravity 1 0..2 0.05 Drop distance|下落距离

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float E = smoothstep(0.0, 1.0, t);
    float theta = 1.48 * E;
    float cT = cos(theta);
    float sT = sin(theta);

    float W = u.win.z;
    float H = u.win.w;
    float2 topC = float2(u.win.x + W * 0.5, u.win.y);

    // Exact closed-form inverse of (k*x, k*y*cos(theta) + 52*E^2), k = 1 / (1 + 0.42*v*sin(theta)).
    float dx = p.x - topC.x;
    float dy = p.y - topC.y - 52.0 * s * E * E * u.params.x;
    if (dy < 0.0) return float4(0.0);

    float denom = H * cT - 0.42 * sT * dy;
    if (denom <= 1e-4) return float4(0.0);

    float v = dy / denom;
    if (v < 0.0 || v > 1.0) return float4(0.0);

    float invK = 1.0 + 0.42 * v * sT;
    float sx = dx * invK;
    if (abs(sx) > W * 0.5) return float4(0.0);

    float2 src = float2(topC.x + sx, topC.y + v * H);
    float4 col = sampleWindow(tex, u, src);
    if (col.a <= 0.001) return float4(0.0);

    // Subtle weight shading as the page turns downward away from overhead light.
    float shade = 1.0 - (0.30 * v + 0.10) * sT;
    col.rgb *= shade;

    // Constant screen-space thickness paper fore-edge (doesn't thin out as the page tilts edge-on).
    float bottomProjY = H * cT / (1.0 + 0.42 * sT);
    float distToBottomPt = (bottomProjY - dy) / s;
    float foreEdge = (1.0 - smoothstep(2.2, 3.6, distToBottomPt)) * sT;
    col.rgb = mix(col.rgb, float3(0.99, 0.94, 0.84) * col.a, foreEdge * 0.55);

    // Clean fade during the final 25%.
    float fade = 1.0 - smoothstep(0.75, 1.0, t);
    return col * fade * canvasEdgeFade(u, p, 12.0 * s);
}
