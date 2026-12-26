// @name Melt
// @name.zh 融化
// @author Folio
// @description Melts like warm wax: the bottom edge sags into glossy drips that run down and away.
// @description.zh 像受热的蜡一样融化：底边垂成一道道发亮的蜡滴，往下流走。
// @duration 1.2
// @padding 280
// @events close, quit, minimize
// @param gravity 1 0.3..1.8 0.05 Drip length|滴落长度

// Drip profile at x (pixels). Returns (length 0..1, position across the drip -1..1).
float2 melt_drips(float x, float cellW, float seed) {
    float ci = floor(x / cellW);
    float2 best = float2(0.0, 0.0);
    for (int k = -1; k <= 1; k++) {
        float c = ci + float(k);
        float3 r = hash32(float2(c * 1.31 + 4.0, seed * 17.0 + 2.0));
        if (r.z < 0.18) continue;
        float center = (c + 0.22 + 0.56 * r.x) * cellW;
        float w = mix(0.16, 0.40, r.y) * cellW;
        float dx = (x - center) / w;
        if (abs(dx) >= 1.0) continue;
        float len = mix(0.30, 1.0, (r.z - 0.18) / 0.82);
        float shape = pow(max(1.0 - dx * dx, 0.0), 0.42);
        float v = len * shape;
        if (v > best.x) best = float2(v, dx);
    }
    return best;
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 W = windowSize(u);
    float H = W.y;
    float top = u.win.y;
    float x = p.x - u.win.x;
    // Fast horizontal reject for the wide 280 pt side padding.
    if (x < -1.0 || x > W.x + 1.0) return float4(0.0);

    float eSag = easeInOutQuad(remap01(t, 0.0, 0.9));
    float eDrip = easeInCubic(remap01(t, 0.04, 1.0));
    float slide = easeInCubic(remap01(t, 0.45, 1.0)) * 0.35 * H;
    // Quick vertical coarse reject before drip noise.
    if (p.y < top + slide - 1.0 || p.y > top + H + 0.24 * H * eSag + 1.15 * H * eDrip + slide + 1.0) {
        return float4(0.0);
    }

    float cellW = clamp(W.x / 9.0, 40.0 * s, 110.0 * s);
    float2 drip = melt_drips(x, cellW, u.seed);
    float sagN = noise(float2(x / W.x * 3.0 + u.seed * 9.0, 0.5));

    float sag = (0.10 + 0.14 * sagN) * H * eSag;
    float dripLen = drip.x * 1.15 * H * eDrip * u.params.x;

    float yTop = top + sag * 0.3 + slide;
    float yBot = top + H + sag + dripLen + slide;
    if (p.y < yTop - 1.0 || p.y > yBot + 1.0) return float4(0.0);

    // Invert strictly monotonic y(v) = yTop + linear*v + dripLen*v^5:
    // Closed-form for non-dripping columns; safeguarded Newton-Raphson (5 iters) for dripping columns.
    float lin = H + 0.7 * sag;
    float target = p.y - yTop;
    float v;
    if (dripLen <= 0.001) {
        v = clamp(target / max(lin, 1.0), 0.0, 1.0);
    } else {
        float lo = 0.0, hi = 1.0;
        v = clamp(target / max(lin + dripLen, 1.0), 0.0, 1.0);
        for (int i = 0; i < 6; i++) {
            float v2 = v * v;
            float v4 = v2 * v2;
            float f = lin * v + dripLen * v4 * v - target;
            if (abs(f) < 0.05) break;
            if (f < 0.0) lo = v; else hi = v;
            float df = lin + 5.0 * dripLen * v4;
            float nextV = v - f / max(df, 1e-4);
            v = (nextV > lo && nextV < hi) ? nextV : 0.5 * (lo + hi);
        }
    }

    float v2 = v * v;
    float stretch = (sag * 0.7 + dripLen * 5.0 * (v2 * v2)) / H;
    float2 uv = float2(x / W.x, v);
    float4 col = tex.sample(exitSampler, uv, level(clamp(log2(1.0 + stretch) * 1.1, 0.0, 4.0)));

    // Glossy cylinder shading on the drips.
    float onDrip = remap01(stretch, 0.3, 2.0) * step(0.001, drip.x);
    float nx = clamp(drip.y, -1.0, 1.0);
    float diffuse = 0.78 + 0.22 * sqrt(max(1.0 - nx * nx, 0.0)) - 0.12 * nx;
    float specBase = max(1.0 - abs(nx + 0.35) * 2.2, 0.0);
    float spec = (specBase * specBase * specBase) * 0.45;
    col.rgb *= mix(1.0, diffuse, onDrip);
    col.rgb += float3(spec * onDrip) * col.a;
    col.rgb *= mix(float3(1.0), float3(1.0, 0.94, 0.88), eSag * 0.5);

    float border = min(min(p.x, p.y), min(u.size.x - p.x, u.size.y - p.y));
    float edgeFade = smoothstep(0.0, 90.0 * s, border);
    float fade = 1.0 - easeInQuad(remap01(t, 0.6, 1.0));
    return col * fade * mix(1.0, edgeFade, remap01(t, 0.0, 0.2));
}
