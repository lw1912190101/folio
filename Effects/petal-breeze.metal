// @name Petal Breeze
// @name.zh 樱花吹雪
// @author Folio
// @description A slanting breeze carries cherry petals across the space the window left.
// @description.zh 一阵斜风拂过，粉白相间的樱花瓣从窗口原位打着旋儿飘远。
// @duration 1.10
// @padding 148
// @events close, quit, minimize
// @exit independent
// @param density 1 0.55..1.4 0.05 Petal density|花瓣密度
// @param wind 1 -1..1.25 0.05 Wind · left to right|风向与风力（左 → 右）

// A tapered petal with a shallow cleft at the tip and a shaded central fold.
float4 cherryPetal(float2 d, float3 r, float age) {
    float width = mix(7.5, 12.0, r.z);
    float tilt = sin(r.x * TAU + 6.0 * age);
    float2 q = rot(r.y * TAU + (r.z - 0.46) * 9.0 * age) * d / width;
    q.x /= 0.38 + 0.62 * abs(tilt);
    q.x += 0.14 * q.y * q.y;
    float notch = max(0.0, 0.26 - abs(q.x) * 1.45);
    float2 shape = float2(q.x * (1.52 + 0.43 * q.y), q.y - notch * min(1.0, max(0.0, -q.y * 2.0)));
    float a = 1.0 - smoothstep(0.92, 1.06, length(shape));
    float3 base = mix(float3(1.0, 0.39, 0.58), float3(1.0, 0.79, 0.83), r.x);
    float3 color = mix(base, float3(1.0, 0.94, 0.91), saturate(0.45 - 0.5 * q.y));
    color *= 0.89 + 0.11 * tilt * smoothstep(-0.12, 0.12, q.x);
    return premul(color, a);
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t >= 1.0) return float4(0.0);

    float2 size = windowSize(u) / u.scale;
    float2 q = (p - u.win.xy) / u.scale;
    float4 col = float4(0.0);

    // A few petals lead the sweep so the first frame already has motion.
    // Invert the same delay used below to keep the cell search local.
    float2 grid = clamp(round(size / 59.0 * u.params.x), float2(3.0), float2(22.0, 16.0));
    float2 cell = size / grid;
    float speed = min(330.0, size.x * 0.82) * u.params.y;
    float slope = 1.0 - speed * 0.44 / size.x;
    float2 estimate = float2((q.x - speed * (t + 0.15)) / slope, q.y);
    // Release offsets contribute at most 0.04 * speed in X. Vertical
    // motion spans -35..85 pt, plus a conservative 18 pt petal radius.
    float reach = (0.04 * abs(speed) + 18.0) / slope;
    int2 lo = max(int2(0), int2(floor((estimate - float2(reach, 103)) / cell)));
    int2 hi = min(int2(grid) - 1, int2(floor((estimate + float2(reach, 53)) / cell)));
    if (any(lo > hi)) return col;
    float edgeFade = canvasEdgeFade(u, p, 34.0 * u.scale);
    for (int y = lo.y; y <= hi.y; ++y) {
        for (int x = lo.x; x <= hi.x; ++x) {
            float3 r = hash32(float2(x, y) + u.seed * 67.3);
            float2 start = (float2(x, y) + 0.08 + 0.84 * r.xy) * cell;
            float delay = -0.19 + dot(start / size, float2(0.44, 0.08));
            float age = t - delay;
            float dx = q.x - start.x - speed * age;
            if (age <= 0.0 || age >= 0.70 || abs(dx) > 18.0) continue;
            float dy = q.y - start.y - 50.0 * age * age
                     - 35.0 * sin(7.0 * age + TAU * r.z) * smoothstep(0.0, 0.22, age);
            if (abs(dy) > 18.0) continue;
            float life = smoothstep(0.0, 0.065, age) * (1.0 - smoothstep(0.30, 0.70, age))
                       * (1.0 - smoothstep(0.89, 1.0, t));
            col = over(cherryPetal(float2(dx, dy), r, age) * (life * edgeFade), col);
        }
    }
    return col;
}
