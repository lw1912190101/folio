// @name Pixel Dissolve
// @name.zh 像素消散
// @author Folio
// @description The window crumbles into square pixels that lift off in a wave and float away.
// @description.zh 窗口碎成方块像素，像波浪一样一块块飘起、缩小、消散。
// @duration 0.95
// @padding 230
// @events close, quit, minimize
// @param size 11 9..25 1 Block size|像素块大小

// Every block moves along the same direction D (only its speed differs), so the block
// covering a pixel can be found by walking the block grid backwards along -D (DDA).

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float S = u.scale;
    float B = u.params.x * S;                                   // block size in pixels
    float2 grid = ceil(u.win.zw / B);

    // Drift: upward, tilted a little by the seed.
    float ang = (u.seed - 0.5) * 0.7;
    float2 D = float2(sin(ang), -cos(ang));
    if (abs(D.x) < 0.02) D.x = 0.02;
    D = normalize(D);
    float L = min(150.0 + 0.25 * u.win.z / S, 380.0) * S; // travel distance in pixels

    // Dynamic max displacement at current time t (no block can move further than this yet).
    float maxLt = clamp((t - 0.02) / 0.33, 0.0, 1.0);
    float maxMovePx = L * (0.2 * maxLt + 0.8 * maxLt * maxLt) * 1.15;
    if (maxMovePx <= 0.001) return sampleWindow(tex, u, p);

    // Ray-AABB intersection in block-grid space [0, grid] along rd = -D to skip empty sky & cap DDA length.
    float2 ro = (p - u.win.xy) / B;
    float2 rd = -D;
    float2 invRd = 1.0 / rd;
    float2 t0 = (float2(0.0) - ro) * invRd;
    float2 t1 = (grid - ro) * invRd;
    float2 tNear = min(t0, t1);
    float2 tFar  = max(t0, t1);
    float tEnter = max(max(tNear.x, tNear.y), 0.0);
    float maxT   = min(min(tFar.x, tFar.y) + 1.5, maxMovePx / B + 1.5);
    if (tEnter > maxT) return float4(0.0);

    // Wave direction for the stagger.
    float pick = fract(u.seed * 7.31);
    float2 sweepDir = pick < 0.34 ? float2(0.0, 1.0)
                    : (pick < 0.67 ? normalize(float2(0.7, 1.0)) : normalize(float2(-0.7, 1.0)));
    float sweepNorm = 0.5 * (abs(sweepDir.x) + abs(sweepDir.y));

    // O(1) fast path for pixels whose entire candidate ray segment sits ahead of the detachment wave.
    float2 segA = (ro + rd * tEnter) / grid;
    float2 segB = (ro + rd * maxT) / grid;
    float swA = dot(segA - 0.5, sweepDir) / sweepNorm * 0.5 + 0.5;
    float swB = dot(segB - 0.5, sweepDir) / sweepNorm * 0.5 + 0.5;
    float minSweep = min(swA, swB) - (1.0 / min(grid.x, grid.y));
    if (t <= 0.02 + max(minSweep, 0.0) * 0.50) {
        return sampleWindow(tex, u, p);
    }

    float seedOffset = floor(u.seed * 97.0);
    float3 glintCol = mix(float3(1.0), u.accent.rgb, 0.35);

    // Start DDA right at the window entry instead of walking empty cells outside the window.
    float tStart = max(tEnter - 0.001, 0.0);
    float2 startPos = ro + rd * tStart;
    float2 cell = floor(startPos);
    float2 stp = sign(rd);
    float2 tDelta = abs(invRd);
    float2 tMax = tStart + (select(cell, cell + 1.0, stp > 0.0) - startPos) * invRd;

    float4 result = float4(0.0);
    for (int i = 0; i < 84; i++) {
        if (all(cell >= 0.0) && all(cell < grid)) {
            float2 cuv = (cell + 0.5) / grid;
            float sweep = dot(cuv - 0.5, sweepDir) / sweepNorm * 0.5 + 0.5;
            float delayMin = 0.02 + sweep * 0.50;
            if (t > delayMin || i <= 2) {
                float h = hash21(cell + seedOffset);
                float delay = delayMin + h * 0.13;
                float lt = clamp((t - delay) / 0.33, 0.0, 1.0);
                float m = L * (0.2 * lt + 0.8 * lt * lt) * (0.85 + 0.3 * hash11(h * 91.7));
                float shrink = 1.0 - 0.62 * lt;
                float2 cc = u.win.xy + (cell + 0.5) * B;
                float2 d = p - (cc + D * m);
                float halfB = 0.5 * B * shrink;
                float md = max(abs(d.x), abs(d.y));
                if (md <= halfB + 0.75) {
                    float cov = lt > 0.0 ? clamp(halfB - md + 0.75, 0.0, 1.0) : (md <= halfB ? 1.0 : 0.0);
                    float4 col = tex.sample(exitSampler, toWindowUV(u, lt > 0.0 ? cc + d / shrink : p), level(0.0));
                    float glint = lt * (1.0 - lt) * 4.0;
                    col.rgb += glintCol * col.a * 0.28 * glint * glint;
                    col *= (1.0 - smoothstep(0.35, 1.0, lt)) * cov;
                    result = over(col, result);
                }
            }
        }
        float tNext = min(tMax.x, tMax.y);
        if (tNext > maxT) break;
        if (tMax.x < tMax.y) { tMax.x += tDelta.x; cell.x += stp.x; }
        else                 { tMax.y += tDelta.y; cell.y += stp.y; }
    }
    return result;
}
