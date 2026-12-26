// @name Dust
// @name.zh 灰飞烟灭
// @author Folio
// @description A sweep turns the window into fine dust that drifts up and away on the wind.
// @description.zh 窗口从一侧开始化成细小的灰烬，被风吹散、飘向远处。
// @duration 1.35
// @padding 260
// @events close, quit, minimize
// @exit hybrid
// @param particleSize 1 0.65..2.5 0.05 Particle size|粒子大小

// Particles belong to one of DUST_K "wind classes". Inside a class every particle shares a
// direction and speed, and release time varies smoothly with position, so the source of a
// pixel can be found per class with a short fixed-point iteration.

constant int DUST_K = 6;

inline float4 dust_sample(texture2d<float> tex, constant Exit& u, float2 pos) {
    return tex.sample(exitSampler, toWindowUV(u, pos), level(0.0));
}

inline float dust_release(float2 s, constant Exit& u, float ltr, float S) {
    float2 uv = (s - u.win.xy) / u.win.zw;
    float x = ltr > 0.0 ? uv.x : 1.0 - uv.x;
    float n = noise(s / (75.0 * S) + u.seed * 17.0);
    return 0.04 + 0.40 * clamp(x, -0.2, 1.2) + 0.12 * n + 0.03 * clamp(uv.y, 0.0, 1.0);
}

// When the desktop is already exposed, scatter sparse flecks on independent
// air currents. Inverse drift needs only one cell lookup per current.
float4 dust_flecks(float2 p, constant Exit& u) {
    float t = u.progress;
    float2 size = windowSize(u) / u.scale;
    float2 local = (p - u.win.xy) / u.scale;
    float signX = fract(u.seed * 3.7) > 0.7 ? -1.0 : 1.0;
    float pitch = 8.0 + 3.0 * u.params.x;
    float4 color = float4(0.0);
    for (int i = 0; i < 3; ++i) {
        float n = float(i);
        float2 wind = float2(signX * (95.0 + 46.0 * n), -138.0 + 40.0 * n);
        float2 q = local - wind * (t * (0.4 + 0.6 * t));
        q.y += 11.0 * t * sin(q.x / 59.0 + n + t * 7.0);
        if (any(q < 0.0) || any(q >= size)) continue;
        float2 cell = floor(q / pitch);
        float3 r = hash32(cell + 17.3 * u.seed + 81.0 * n);
        float2 center = (cell + 0.29 + 0.42 * r.xy) * pitch;
        float x = center.x / size.x;
        float age = t + 0.21 - 0.58 * (signX > 0.0 ? x : 1.0 - x) - 0.12 * r.z;
        if (age <= 0.0 || age >= 0.53) continue;
        float radius = (0.75 + 0.98 * r.y) * u.params.x * (1.0 - age);
        float a = 1.0 - smoothstep(radius - 0.5, radius + 0.5, length(q - center));
        if (a <= 0.0) continue;
        a *= smoothstep(0.0, 0.065, age) * (1.0 - smoothstep(0.15, 0.53, age));
        float3 tint = mix(float3(0.42, 0.37, 0.34), float3(1.0, 0.88, 0.72), r.x);
        color = over(premul(tint, 0.95 * a), color);
    }
    return color * canvasEdgeFade(u, p, 24.0 * u.scale) * (1.0 - smoothstep(0.88, 1.0, t));
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t >= 1.0) return float4(0.0);
    if (!u.hasSnapshot) return dust_flecks(p, u);
    if (t <= 0.0) return sampleWindow(tex, u, p);

    float S = u.scale;
    float P = 2.5 * S * u.params.x;                                       // particle size
    float ltr = fract(u.seed * 3.7) > 0.7 ? -1.0 : 1.0;      // sweep direction
    float2 baseDir = normalize(float2(ltr, -0.6));
    float L = min(170.0 + 0.2 * u.win.z / S, 320.0) * S;     // travel
    const float life = 0.34;
    float ltMax = clamp((t - 0.04) / life, 0.0, 1.0);
    float curMaxTravel = L * 1.45 * (0.25 * ltMax + 0.75 * ltMax * ltMax) + 36.0 * S;

    // Tight time-dependent bounding cull: dust only travels upward and with the wind.
    float margin = 24.0 * S;
    if (p.y > u.win.y + u.win.w + margin || p.y < u.win.y - curMaxTravel) return float4(0.0);
    if (ltr > 0.0 && (p.x < u.win.x - margin || p.x > u.win.x + u.win.z + curMaxTravel)) return float4(0.0);
    if (ltr < 0.0 && (p.x > u.win.x + u.win.z + margin || p.x < u.win.x - curMaxTravel)) return float4(0.0);

    // Exact O(1) fast path: before local release time, relP == 0 and lt == 0 for every wind class.
    float relHere = dust_release(p, u, ltr, S);
    if (t <= relHere) {
        return sampleWindow(tex, u, p);
    }

    // Smooth turbulence, only where the window has already let go.
    float relP = clamp((t - max(relHere, 0.02)) * 4.0, 0.0, 1.0);
    if (relP > 0.0) {
        float2 tp = p / (38.0 * S);
        float motion = t * 1.35;
        float2 w = float2(noise(tp + float2(0.0, motion * 1.3)), noise(tp + float2(5.2, 1.3 - motion * 1.1))) - 0.5;
        p += w * 32.0 * S * relP;
    }

    float seedOff = floor(u.seed * 31.0);
    float2 cf0 = (p - u.win.xy) / P;
    int cls0 = int(hash21(floor(cf0) + seedOff) * float(DUST_K));
    float baseDelay = float(cls0) / float(DUST_K) * 0.08;
    float4 base = (t <= relHere + baseDelay) ? dust_sample(tex, u, p) : float4(0.0);

    float4 dust = float4(0.0);
    for (int k = 0; k < DUST_K; k++) {
        float fk = float(k);
        float delay = fk / float(DUST_K) * 0.08;
        float lt = clamp((t - relHere - delay) / life, 0.0, 1.0);
        if (lt <= 0.0) continue;

        float ang = (hash11(fk * 3.1 + 1.7 + seedOff) - 0.5) * 0.9;
        float spd = 0.55 + 0.9 * hash11(fk * 7.3 + 4.1 + seedOff);
        float2 D = rot(ang * ltr) * baseDir;

        // Solve s = p - D * travel(release(s)) (2 iterations + final lt sync).
        float2 s = p - D * (L * spd * (0.25 * lt + 0.75 * lt * lt));
        lt = clamp((t - dust_release(s, u, ltr, S) - delay) / life, 0.0, 1.0);
        if (lt <= 0.0) continue;
        s = p - D * (L * spd * (0.25 * lt + 0.75 * lt * lt));
        lt = clamp((t - dust_release(s, u, ltr, S) - delay) / life, 0.0, 1.0);
        if (lt <= 0.0) continue;

        float2 cf = (s - u.win.xy) / P;
        float2 cell = floor(cf);
        int cls = int(hash21(cell + seedOff) * float(DUST_K));
        if (cls != k) continue;

        float h2 = hash21(cell * 1.7 + 3.3);
        float ltp = clamp(lt * (0.75 + 0.55 * h2), 0.0, 1.0);
        if (ltp >= 1.0) continue;
        float shrink = 1.0 - 0.55 * ltp;
        float2 local = fract(cf) - 0.5;
        if (max(abs(local.x), abs(local.y)) > 0.5 * shrink) continue;
        float4 col = dust_sample(tex, u, u.win.xy + (cell + 0.5 + local / shrink) * P);
        if (col.a <= 0.001) continue;
        float lum = luminance(col.rgb / max(col.a, 1e-3));
        float3 ash = float3(0.36, 0.32, 0.29) * (0.55 + 0.7 * lum) * col.a;
        col.rgb = mix(col.rgb, ash, smoothstep(0.0, 0.7, ltp) * 0.85);
        col *= 1.0 - smoothstep(0.25, 1.0, ltp);
        dust = over(col, dust);
    }
    return over(dust, base);
}
