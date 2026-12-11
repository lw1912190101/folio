// @name Confetti
// @name.zh 彩纸礼花
// @author Folio
// @description The window pops and bursts into a shower of fluttering paper confetti.
// @description.zh 窗口“啵”地一下炸成漫天飘落的彩色纸屑。
// @duration 1.4
// @padding 280
// @events close, quit, minimize

constant float3 confetti_colors[8] = {
    float3(1.00, 0.30, 0.38), float3(1.00, 0.78, 0.18), float3(0.28, 0.84, 0.46),
    float3(0.24, 0.58, 1.00), float3(0.70, 0.40, 1.00), float3(1.00, 0.50, 0.78),
    float3(0.18, 0.86, 0.92), float3(1.00, 0.58, 0.20)
};

// One confetti piece at offset d from its center. Returns premultiplied color.
float4 confetti_piece(float2 d, float Tp, float3 r, int ci, float s) {
    float size = mix(6.0, 11.5, r.x) * s;
    if (dot(d, d) > size * size * 1.3) return float4(0.0);
    d = rot(-(r.y * TAU + (r.z - 0.5) * 24.0 * Tp)) * d;
    float flip = cos(Tp * mix(7.0, 16.0, r.z) + r.x * TAU);
    float cov;
    if (r.y < 0.2) {
        float2 e = d / float2(max(abs(flip), 0.15), 1.0);           // round sequin
        cov = 1.0 - smoothstep(-0.6 * s, 0.6 * s, length(e) - size * 0.55);
    } else {
        float2 hs = float2(size * 0.95, size * 0.42 * max(abs(flip), 0.07));
        cov = 1.0 - smoothstep(-0.6 * s, 0.6 * s, sdBox(d, hs));
    }
    if (cov <= 0.0) return float4(0.0);
    float3 col = confetti_colors[ci & 7];
    col *= flip > 0.0 ? 0.78 + 0.22 * flip : 0.58 + 0.22 * -flip;   // two-tone paper
    float af = abs(flip);
    float af2 = af * af;
    float af4 = af2 * af2;
    float af8 = af4 * af4;
    col += (af8 * af8) * 0.35;                                       // sheen when facing us (faster than pow)
    return premul(col, cov);
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 W = windowSize(u);
    float2 ctr = windowCenter(u);

    // Window: a tiny inflate, then pops away with a white flash. Skip sampling completely once popped.
    float4 win = float4(0.0);
    if (t < 0.17) {
        float inflate = 0.04 * sin(PI * remap01(t, 0.0, 0.12));
        float pop = easeInCubic(remap01(t, 0.08, 0.17));
        float sc = 1.0 + inflate - 0.15 * pop;
        win = sampleWindow(tex, u, ctr + (p - ctr) / sc);
        win.rgb = mix(win.rgb, float3(win.a), 0.75 * remap01(t, 0.06, 0.15));
        win *= 1.0 - pop;
    }

    float4 acc = float4(0.0);

    // Soft burst halo (only active during 0.10..0.40).
    if (t > 0.10 && t < 0.40) {
        float2 q = (p - ctr) / (W * 0.5);
        float ringR = mix(0.5, 1.45, easeOutCubic(remap01(t, 0.10, 0.40)));
        float ringA = remap01(t, 0.10, 0.13) * (1.0 - remap01(t, 0.13, 0.40));
        float dr = (length(q) - ringR) / 0.03;
        float ring = exp(-dr * dr) * ringA;
        acc.rgb += float3(1.0, 0.90, 0.70) * ring * 0.30;
    }

    const float burst = 0.12;
    if (t > burst && t < 0.985) {
        float Tp = (t - burst) * u.duration;
        const float drag = 3.0;
        const float g = 1300.0;
        float ed = (1.0 - exp(-drag * Tp)) / drag;
        float fall = (g * s / drag) * (Tp - ed);
        float spread = (ed * drag) * 85.0 * s;
        float flutterAmp = remap01(Tp, 0.15, 0.6) * 16.0 * s;
        float border = min(min(p.x, p.y), min(u.size.x - p.x, u.size.y - p.y));
        float edgeFade = smoothstep(0.0, 50.0 * s, border);
        float maxPieceR = 13.5 * s;
        float clusterR = spread * 1.5 + flutterAmp + maxPieceR;
        float clusterR2 = clusterR * clusterR;

        // 8 x 7 = 56 spatially stratified clusters x 3 pieces with exact inverse radial grid bounds.
        const int GX = 8, GY = 7;
        float2 cellSz = W / float2(GX, GY);
        float maxW = max(W.x, W.y);
        float vMean = 1100.0 * s * ed;
        float expand = 1.0 + 1.6 * vMean / maxW;
        float maxOutX = 0.5 * W.x / maxW;
        float maxOutY = 0.5 * W.y / maxW;
        float devX = (1.6 * maxOutX * 250.0 + 0.28 * 1350.0) * s * ed + clusterR;
        float devY = ((1.6 * maxOutY + 0.55) * 250.0 + 0.28 * 1350.0) * s * ed + clusterR;
        float2 pUnshifted = p - float2(0.0, fall - 0.55 * vMean);
        float2 estStart = ctr + (pUnshifted - ctr) / expand;
        float2 span = float2(devX, devY) / expand;

        int gx0 = max(0, int(floor((estStart.x - span.x - u.win.x) / cellSz.x)));
        int gx1 = min(GX - 1, int(floor((estStart.x + span.x - u.win.x) / cellSz.x)));
        int gy0 = max(0, int(floor((estStart.y - span.y - u.win.y) / cellSz.y)));
        int gy1 = min(GY - 1, int(floor((estStart.y + span.y - u.win.y) / cellSz.y)));

        if (gx0 <= gx1 && gy0 <= gy1) {
            float seedK = u.seed * 91.3 + 3.0;
            for (int gy = gy0; gy <= gy1; gy++) {
                float fgy = float(gy);
                for (int gx = gx0; gx <= gx1; gx++) {
                    int i = gy * GX + gx;
                    float3 r = hash32(float2(float(gx) * 1.618 + fgy * 7.31 + 0.5, seedK));
                    float2 start = u.win.xy + (float2(gx, gy) + 0.1 + 0.8 * r.xy) * cellSz;
                    float2 out = (start - ctr) / maxW;
                    float2 dir = out * 1.6 + (r.zx - 0.5) * 0.56 + float2(0.0, -0.55);
                    float2 pos = start + dir * (mix(850.0, 1350.0, r.z) * s * ed);
                    pos.y += fall;
                    float2 d0 = p - pos;
                    if (abs(d0.x) > clusterR || abs(d0.y) > clusterR || dot(d0, d0) > clusterR2) continue;

                    for (int j = 0; j < 3; j++) {
                        float3 rj = fract(r * float3(13.17, 7.31, 5.77) * float(j + 1) + r.zxy + float(j) * 0.37);
                        float offY = (rj.y - 0.5) * 2.0 * spread;
                        // Fast Y reject before evaluating trig flutter for X.
                        if (abs(d0.y - offY) > maxPieceR) continue;
                        float offX = (rj.x - 0.5) * 2.0 * spread + sin(Tp * mix(5.0, 10.0, rj.z) + rj.x * TAU) * flutterAmp;
                        if (abs(d0.x - offX) > maxPieceR) continue;
                        float4 c = confetti_piece(d0 - float2(offX, offY), Tp, rj, i * 3 + j, s);
                        if (c.a <= 0.0) continue;
                        float life = 1.0 - remap01(t, 0.55 + 0.38 * rj.y, 0.98);
                        acc = over(c * life * edgeFade, acc);
                    }
                }
            }
        }
    }

    float4 res = over(acc, win);
    return res * (1.0 - remap01(t, 0.97, 1.0));
}
