// @name Gilded Edge
// @name.zh 描金
// @author Folio
// @description A warm gilded gleam traces once around the rounded window perimeter and fades out.
// @description.zh 一束温润金光沿圆角窗缘完整游走一周后轻盈消散。
// @duration 0.64
// @padding 16
// @events open
// @param width 1 0.4..2 0.05 Line width|描金宽度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float s = u.scale;
    float d = windowSDF(u, p) / s;
    // Fast skip for pixels far from the gilded rim and comet halo.
    if (abs(d) > 12.0) return float4(0.0);

    float2 q = p - windowCenter(u);
    float2 hs = u.win.zw * 0.5;
    float r = clamp(u.corner, 0.0, min(hs.x, hs.y));
    float2 b = hs - r;

    // Continuous normalized perimeter coordinate sCoord in [0, 1) including all 4 rounded corner arcs.
    float Lx = max(2.0 * b.x, 0.0);
    float Ly = max(2.0 * b.y, 0.0);
    float Lc = 0.5 * PI * r;
    float perim = max(2.0 * Lx + 2.0 * Ly + 4.0 * Lc, 1.0);

    float arc = 0.0;
    if (q.x > b.x && q.y < -b.y) {
        float ang = atan2(q.y + b.y, q.x - b.x);
        arc = Lx + (ang + 0.5 * PI) * r;
    } else if (q.x > b.x && q.y > b.y) {
        float ang = atan2(q.y - b.y, q.x - b.x);
        arc = Lx + Lc + Ly + ang * r;
    } else if (q.x < -b.x && q.y > b.y) {
        float ang = atan2(q.y - b.y, q.x + b.x);
        arc = 2.0 * Lx + 2.0 * Lc + Ly + (ang - 0.5 * PI) * r;
    } else if (q.x < -b.x && q.y < -b.y) {
        float ang = atan2(q.y + b.y, q.x + b.x);
        arc = 2.0 * Lx + 3.0 * Lc + 2.0 * Ly + (ang + PI) * r;
    } else {
        float dxEdge = abs(q.x) - hs.x;
        float dyEdge = abs(q.y) - hs.y;
        if (dyEdge >= dxEdge) {
            if (q.y < 0.0) {
                arc = clamp(q.x + b.x, 0.0, Lx);
            } else {
                arc = Lx + 2.0 * Lc + Ly + clamp(b.x - q.x, 0.0, Lx);
            }
        } else {
            if (q.x >= 0.0) {
                arc = Lx + Lc + clamp(q.y + b.y, 0.0, Ly);
            } else {
                arc = 2.0 * Lx + 3.0 * Lc + Ly + clamp(b.y - q.y, 0.0, Ly);
            }
        }
    }

    float sCoord = arc / perim;
    float E = smoothstep(0.0, 1.0, t);
    float h = fract(sCoord - E + 0.5) - 0.5;
    float g = exp(-(h / 0.10) * (h / 0.10));

    float env = sin(PI * t);
    float rLine = 1.0 - smoothstep(1.6 * u.params.x, 2.7 * u.params.x, abs(d));
    float rHalo = exp(-(d / 5.8) * (d / 5.8)) * g;

    float lineA = env * rLine * (0.36 + 0.48 * g);
    float haloA = env * rHalo * 0.44;
    float alpha = clamp(max(lineA, haloA), 0.0, 0.86);
    if (alpha <= 0.0005) return float4(0.0);

    float3 antiqueGold = float3(0.66, 0.41, 0.14);
    float3 brightGold  = float3(1.00, 0.94, 0.70);
    float3 specular    = float3(1.00, 0.98, 0.88);
    float3 rgb = mix(antiqueGold, brightGold, smoothstep(0.06, 0.85, g));
    rgb = mix(rgb, specular, 0.45 * g * g);
    return premul(rgb, alpha);
}
