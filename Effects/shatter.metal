// @name Shatter
// @name.zh 玻璃碎裂
// @author Folio
// @description Cracks like glass from the click point; shards tumble and fall away.
// @description.zh 从点击处像玻璃一样裂开，碎片翻滚着坠落。
// @duration 1.05
// @padding 240
// @events close, quit, minimize
// @param density 1 0.5..1.4 0.05 Shard density|碎片密度
// @param gravity 1 0.45..1.65 0.05 Gravity|重力
// @param glint 1 0..2 0.05 Glass highlights|玻璃高光
// @param wind 0 -1..1 0.05 Wind · left to right|风向与风力（左 → 右）

// Jittered grid vertex in pixels. Border vertices stay on the window edge so the
// shards tessellate the window exactly.
float2 shatter_vertex(constant Exit& u, int i, int j, int cols, int rows, float2 cell) {
    float2 jit = (hash22(float2(i, j) * 1.37 + u.seed * 97.0) - 0.5) * 0.72 * cell;
    if (i == 0 || i == cols) jit.x = 0.0;
    if (j == 0 || j == rows) jit.y = 0.0;
    return u.win.xy + float2(i, j) * cell + jit;
}

inline float shatter_cross(float2 a, float2 b, float2 p) {
    return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
}

inline bool shatter_inside(float2 p, float2 a, float2 b, float2 c) {
    float d1 = shatter_cross(a, b, p), d2 = shatter_cross(b, c, p), d3 = shatter_cross(c, a, p);
    bool neg = (d1 < 0.0) || (d2 < 0.0) || (d3 < 0.0);
    bool pos = (d1 > 0.0) || (d2 > 0.0) || (d3 > 0.0);
    return !(neg && pos);
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    float s = u.scale;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 W = windowSize(u);
    float aspect = W.x / W.y;
    // Use identical control values for trajectory inversion and conservative culling.
    float gravity = 1150.0 * u.params.y;
    float wind = 120.0 * u.params.w;
    int cols = clamp(int(round(sqrt(24.0 * u.params.x * aspect))), 3, 8);
    int rows = clamp(int(round(24.0 * u.params.x / float(cols))), 3, 7);
    float2 cell = W / float2(cols, rows);
    float2 impact = clamp(u.cursor, u.win.xy + 6.0 * s, u.win.xy + W - 6.0 * s);
    float maxDist = length(W);
    // Keep motion and culling on the same authored clock at every playback speed.
    const float dur = 1.05;
    const float startT = 0.075;
    float bound = length(cell) * 0.88;
    float bound2 = bound * bound;
    float pivotR = length(cell) / 6.0 + 0.02;

    // Cracks race out from the impact point, then fade once shards fly.
    float crackR = maxDist * easeOutCubic(remap01(t, 0.0, 0.07));
    float crackVis = remap01(t, 0.0, 0.02) * (1.0 - remap01(t, 0.16, 0.34));

    // Soft fade near the canvas border so falling shards never get cut off hard.
    float border = min(min(p.x, p.y), min(u.size.x - p.x, u.size.y - p.y));
    float edgeFade = smoothstep(0.0, 70.0 * s, border);

    // Tight global grid culling.
    float Tmax = max(t - startT, 0.0) * dur;
    float xReach = Tmax <= 0.0 ? 0.90 * cell.x : ((370.0 + abs(wind)) * s * Tmax + bound + 0.25 * cell.x);
    float yDrop = Tmax <= 0.0 ? 0.90 * cell.y : (270.0 * s * Tmax + gravity * s * Tmax * Tmax + bound + 0.25 * cell.y);
    float yRise = Tmax <= 0.0 ? 0.90 * cell.y : (min(540.0 * s * Tmax, 65.0 * s / u.params.y) + bound + 0.25 * cell.y);
    // The cheap rejection test below measures the displacement of each
    // cell center. The candidate index interval must use that same origin.
    float2 centered = p - u.win.xy - 0.5 * cell;
    int i0 = max(0, int(ceil((centered.x - xReach) / cell.x)));
    int i1 = min(cols - 1, int(floor((centered.x + xReach) / cell.x)));
    int j0 = max(0, int(ceil((centered.y - yDrop) / cell.y)));
    int j1 = min(rows - 1, int(floor((centered.y + yRise) / cell.y)));
    if (i1 < i0 || j1 < j0) return float4(0.0);

    float4 shards = float4(0.0);
    float endFade = 1.0 - remap01(t, 0.9, 1.0);
    for (int j = j0; j <= j1; j++) {
        for (int i = i0; i <= i1; i++) {
            float2 cid = float2(i, j);
            float2 o = u.win.xy + cid * cell;
            // Tight directional cell-level cull before inspecting either triangle.
            float2 cc = o + 0.5 * cell;
            float2 toCell = cc - impact;
            float cDist = length(toCell);
            float minDelay = startT + 0.30 * max(cDist - pivotR, 0.0) / maxDist;
            float Tc = max(t - minDelay, 0.0) * dur;
            if (Tc <= 0.0) {
                if (abs(p.x - cc.x) > 0.88 * cell.x || abs(p.y - cc.y) > 0.88 * cell.y) continue;
            } else {
                float maxDelay = startT + 0.30 * (cDist + pivotR) / maxDist + 0.05;
                float Tmin = max(t - maxDelay, 0.0) * dur;
                if (Tmin >= 0.92 * dur) continue;
                float padX = bound + 0.20 * cell.x;
                float padY = bound + 0.20 * cell.y;
                if (cDist > length(cell)) {
                    float2 cDir = toCell / cDist;
                    float vxMin = min(cDir.x * 70.0, cDir.x * 300.0) - 90.0 + wind;
                    float vxMax = max(cDir.x * 70.0, cDir.x * 300.0) + 90.0 + wind;
                    float xLo = cc.x + min(0.0, vxMin * s * Tc) - padX;
                    float xHi = cc.x + max(0.0, vxMax * s * Tc) + padX;
                    if (p.x < xLo || p.x > xHi) continue;
                    float vyMin = min(cDir.y * 70.0, cDir.y * 300.0) - 260.0;
                    float vyMax = max(cDir.y * 70.0, cDir.y * 300.0) - 10.0;
                    float tMinY = clamp(-vyMin / (2.0 * gravity), Tmin, Tc);
                    float yLo = cc.y + (vyMin * s * tMinY + gravity * s * tMinY * tMinY) - padY;
                    float yHi = cc.y + max(0.0, vyMax * s * Tc + gravity * s * Tc * Tc) + padY;
                    if (p.y < yLo || p.y > yHi) continue;
                } else {
                    float cxReach = (370.0 + abs(wind)) * s * Tc + padX;
                    if (abs(p.x - cc.x) > cxReach) continue;
                    float tMinY = clamp(540.0 / (2.0 * gravity), Tmin, Tc);
                    float yLo = cc.y + (-540.0 * s * tMinY + gravity * s * tMinY * tMinY) - padY;
                    float yHi = cc.y + 270.0 * s * Tc + gravity * s * Tc * Tc + padY;
                    if (p.y < yLo || p.y > yHi) continue;
                }
            }

            bool diag = hash21(cid + u.seed * 31.7) > 0.5;
            for (int k = 0; k < 2; k++) {
                // Unjittered triangle (for a stable pivot) — exact vertices fetched on demand.
                float2 a0, b0, c0;
                if (!diag) {
                    a0 = o; b0 = o + float2(cell.x, 0.0); c0 = o + (k == 0 ? cell : float2(0.0, cell.y));
                    if (k == 1) { b0 = o + cell; }
                } else {
                    if (k == 0) { a0 = o; b0 = o + float2(cell.x, 0.0); c0 = o + float2(0.0, cell.y); }
                    else        { a0 = o + float2(cell.x, 0.0); b0 = o + cell; c0 = o + float2(0.0, cell.y); }
                }
                float2 pivot = (a0 + b0 + c0) / 3.0;

                float3 r = hash32(cid * 1.73 + float(k) * 13.1 + u.seed * 53.0);
                float2 toP = pivot - impact + float2(0.01, 0.013);
                float dist = length(toP);
                float delay = startT + 0.30 * dist / maxDist + 0.05 * r.x;
                float T = max(t - delay, 0.0) * dur;
                if (T >= 0.92 * dur) continue;

                float2 q;
                float ang = 0.0;
                float flip = 1.0;
                if (T <= 0.0) {
                    float2 d = p - pivot;
                    if (dot(d, d) > bound2) continue;
                    q = p;
                } else {
                    float2 dir = toP / dist;
                    float2 vel = dir * mix(70.0, 300.0, r.y) * s
                               + float2((r.z - 0.5) * 140.0 + wind, -mix(30.0, 240.0, r.x)) * s;
                    float2 disp = vel * T + float2(0.0, gravity * s * T * T);
                    float2 d = p - (pivot + disp);
                    if (abs(d.x) > bound || abs(d.y) > bound || dot(d, d) > bound2) continue;
                    ang = (r.z - 0.5) * 7.0 * T;
                    flip = cos(mix(3.0, 10.0, r.y) * T);
                    d = rot(-ang) * d;
                    d.x /= (abs(flip) < 0.05 ? 0.05 * sign(flip + 1e-4) : flip);
                    q = pivot + d;
                    if (dot(q - pivot, q - pivot) > bound2) continue;
                }

                // Exact jittered triangle.
                float2 v00 = shatter_vertex(u, i, j, cols, rows, cell);
                float2 v10 = shatter_vertex(u, i + 1, j, cols, rows, cell);
                float2 v01 = shatter_vertex(u, i, j + 1, cols, rows, cell);
                float2 v11 = shatter_vertex(u, i + 1, j + 1, cols, rows, cell);
                float2 A, B, C;
                if (!diag) {
                    if (k == 0) { A = v00; B = v10; C = v11; } else { A = v00; B = v11; C = v01; }
                } else {
                    if (k == 0) { A = v00; B = v10; C = v01; } else { A = v10; B = v11; C = v01; }
                }
                if (!shatter_inside(q, A, B, C)) continue;

                // Explicit LOD: sampling inside the loop is non-uniform control flow.
                float4 col = tex.sample(exitSampler, toWindowUV(u, q), level(0.0));
                if (col.a <= 0.001) continue;

                float edge = min(min(sdSegment(q, A, B), sdSegment(q, B, C)), sdSegment(q, C, A));
                float moving = smoothstep(0.0, 0.06, T);

                // Glass shading: darker when seen from behind, a glint as it tumbles.
                float back = flip < 0.0 ? 1.0 : 0.0;
                col.rgb *= mix(1.0, 0.72 + 0.28 * abs(flip), moving) * (1.0 - 0.18 * back * moving);
                float glint = pow(max(sin(ang * 1.7 + flip * 2.0 + r.x * 6.0), 0.0), 12.0) * 0.55 * moving * u.params.z;
                col.rgb += float3(glint) * col.a;
                // Bright rim on moving shards.
                float rim = (1.0 - smoothstep(0.6 * s, 1.8 * s, edge)) * moving;
                col.rgb = mix(col.rgb, float3(col.a), rim * 0.55);

                // Crack lines on still-attached shards.
                float cracked = step(length(q - impact), crackR) * crackVis * (1.0 - moving);
                float line = 1.0 - smoothstep(0.35 * s, 1.3 * s, edge);
                float halo = exp(-edge / (3.0 * s)) * 0.25;
                col.rgb = mix(col.rgb, float3(col.a), clamp((line + halo) * cracked, 0.0, 1.0));

                float fade = 1.0 - remap01(T / dur, 0.45 + 0.25 * r.y, 0.92);
                // Preserve front-to-back ordering when a fading shard exposes another.
                shards = over(shards, col * fade * mix(1.0, edgeFade, moving));
                if (shards.a >= 1.0) return shards * endFade;
            }
        }
    }
    return shards * endFade;
}
