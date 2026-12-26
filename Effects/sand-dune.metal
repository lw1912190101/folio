// @name Sandfall
// @name.zh 沙漏堆沙
// @author Folio
// @description The upper window erodes downward into a golden granular sand dune piled along the bottom edge, then pours away.
// @description.zh 窗口如流沙般向下崩落，在底边堆起具安息角的金色沙丘，末段整体倾泻滑出。
// @duration 0.78
// @padding 40
// @events close, quit, minimize
// @param height 1 0.5..1.4 0.05 Dune height|沙丘高度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 W = windowSize(u);
    float2 loc = p - u.win.xy;

    // Final pour-out downward shift during the last 30%.
    float pour = easeInCubic(remap01(t, 0.66, 1.0));
    float yShift = 44.0 * s * pour;
    float2 q = float2(loc.x, loc.y - yShift);
    if (q.x < -1.0 * s || q.x > W.x + 1.0 * s || q.y < -1.0 * s || q.y > W.y + 1.0 * s) return float4(0.0);

    float2 uv = q / W;
    float E = smoothstep(0.0, 0.78, t);
    float fade = 1.0 - smoothstep(0.72, 1.0, t);

    // Subtle single-cell granular sand jitter (4 pt cells).
    float2 grainCell = floor(q / (4.0 * s));
    float grainH = hash21(grainCell + u.seed * 41.0);
    float grainNoise = (grainH - 0.5) * 0.035 * smoothstep(0.0, 0.14, t);

    // 1. Upper solid window erodes downward along a gently tilted sand surface.
    float tilt = (u.seed < 0.5 ? 1.0 : -1.0) * 0.14 * (uv.x - 0.5);
    float erodeY = mix(-0.08, 1.08, E) + tilt + grainNoise;

    // 2. Triangular sand dune with natural angle of repose growing along the bottom edge (uv.y near 1.0).
    float peakX = 0.5 + (u.seed - 0.5) * 0.18;
    float duneGrow = smoothstep(0.04, 0.58, t) * (1.0 - 0.35 * pour);
    float duneHeight = max(0.0, 0.44 * u.params.x * duneGrow - 0.62 * abs(uv.x - peakX)) + grainNoise * 0.7;
    float duneTopY = 1.0 - duneHeight;

    // Keep rounded window silhouette at bottom corners cleanly.
    float winSD = windowSDF(u, u.win.xy + q);
    float winMask = 1.0 - smoothstep(-0.75 * s, 0.75 * s, winSD);
    if (winMask <= 0.001) return float4(0.0);

    // Determine whether this pixel is intact window, pouring sand curtain, or piled sand dune.
    float inDune = smoothstep(duneTopY - 0.015, duneTopY + 0.012, uv.y) * step(0.005, duneGrow);
    float inSolid = smoothstep(erodeY - 0.014, erodeY + 0.014, uv.y);

    float4 col = float4(0.0);

    // Intact lower part of the window (not yet eroded and above the rising sand dune).
    if (inSolid > 0.001 && inDune < 0.995) {
        col = sampleWindowUV(tex, uv) * inSolid;
    }

    // Sparse falling sand grains streaming between the eroding edge and the dune crest.
    if (inSolid < 0.95 && inDune < 0.95 && uv.y > erodeY - 0.06 && uv.y < duneTopY + 0.04) {
        // Grain travel is independent of playback speed.
        float2 fallPos = q - float2(0.0, (t * 0.78) * 280.0 * s);
        float2 fCell = floor(fallPos / (5.0 * s));
        float fh = hash21(fCell + u.seed * 67.0);
        if (fh > 0.68) {
            float2 fc = (fCell + 0.5) * (5.0 * s);
            float dist = length(fallPos - fc) / s;
            float gMask = (1.0 - smoothstep(1.0, 2.2, dist)) * smoothstep(0.0, 0.10, t) * (1.0 - pour);
            float3 sandLit = mix(float3(0.84, 0.66, 0.38), float3(0.99, 0.90, 0.68), hash11(fh * 19.0));
            col = over(premul(sandLit, gMask * 0.88 * winMask), col);
        }
    }

    // Sculpted granular sand dune silhouette along the bottom with sunlit crest & shaded slope.
    if (inDune > 0.001) {
        float depth = clamp((uv.y - duneTopY) / max(duneHeight, 0.05), 0.0, 1.0);
        float slopeSide = uv.x < peakX ? 1.0 : -1.0;
        float3 litSand   = float3(0.92, 0.77, 0.50);
        float3 shadeSand = float3(0.66, 0.48, 0.25);
        float3 duneRGB = mix(shadeSand, litSand, 0.5 + 0.35 * slopeSide);
        // Granular sand sparkle + depth shadow near base.
        duneRGB *= (0.86 + 0.28 * grainH) * (1.0 - 0.20 * depth);
        // Sunlit warm ridge highlight right along the dune top.
        float crest = exp(-max(uv.y - duneTopY, 0.0) / 0.035);
        duneRGB = mix(duneRGB, float3(1.0, 0.94, 0.78), crest * 0.45);
        col = over(premul(duneRGB, inDune * winMask), col);
    }

    return col * fade * canvasEdgeFade(u, p, 10.0 * s);
}
