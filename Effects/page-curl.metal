// @name Folio Curl
// @name.zh 书脊翻页
// @author Folio
// @description Fixed along the left spine, a vertical cylindrical page roll curls smoothly across the window from right to left.
// @description.zh 固定左侧书脊，一道竖直圆柱卷边从右向左平滑卷过窗面，露出暖象牙色纸背。
// @duration 0.72
// @padding 32
// @events close, quit, minimize
// @param radius 1 0.5..1.5 0.05 Curl radius|卷曲半径

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float W = u.win.z;
    float H = u.win.w;
    float2 loc = p - u.win.xy;
    if (loc.y < -1.0 * s || loc.y > H + 1.0 * s) return float4(0.0);

    float E = smoothstep(0.0, 1.0, t);
    // Curl band width ~1/5 of window width (cylinder radius R = 0.11 * W -> diameter ~0.22 * W).
    float R = max(W * 0.11, 24.0 * s) * u.params.x * smoothstep(0.0, 0.14, t);
    float cx = mix(W, -R * 1.15, E);

    // Right of the rolling cylinder: cleanly turned away.
    if (loc.x > cx + R) return float4(0.0);
    if (loc.x < -1.0 * s) return float4(0.0);

    float endFade = 1.0 - smoothstep(0.84, 1.0, t);

    // Zone 1: Flat intact page to the left of the roll axis `cx`.
    if (loc.x < cx) {
        float4 col = sampleWindow(tex, u, p);
        if (col.a <= 0.001) return float4(0.0);
        // Soft ambient shadow cast onto the flat sheet by the rising paper roll.
        float shadow = exp(-(cx - loc.x) / max(R * 0.65, 8.0 * s)) * smoothstep(0.0, 0.12, t);
        col.rgb *= 1.0 - 0.34 * shadow;
        return col * endFade;
    }

    // Zone 2: Inside the vertical cylindrical curl band [cx, cx + R].
    if (R < 0.5) return float4(0.0);
    float uCyl = clamp((loc.x - cx) / R, 0.0, 1.0);
    float phi = asin(uCyl);               // [0, PI/2]

    // Upper turned-back paper arc (angle PI - phi): shows warm ivory reverse face with gentle mirrored bleed.
    float srcBackX = cx + (PI - phi) * R;
    float4 outCol = float4(0.0);
    if (srcBackX >= 0.0 && srcBackX <= W) {
        float4 backSrc = sampleWindowSharp(tex, u, u.win.xy + float2(srcBackX, loc.y));
        if (backSrc.a > 0.001) {
            float nz = max(cos(phi), 0.0); // normal facing viewer along cylindrical curve
            float3 ivory = float3(0.99, 0.945, 0.855);
            float3 bleed = backSrc.rgb / max(backSrc.a, 1e-3);
            float3 paper = mix(ivory, bleed, 0.14) * (0.72 + 0.30 * nz);
            // Soft cylindrical highlight near the crest of the page roll.
            float dCrest = (uCyl - 0.68) / 0.24;
            paper += float3(0.16) * exp(-dCrest * dCrest);
            outCol = premul(paper, backSrc.a);
        }
    }

    // Lower curling printed front side underneath (only visible where the upper arc hasn't reached yet).
    if (outCol.a < 0.995) {
        float srcFrontX = cx + phi * R;
        if (srcFrontX >= 0.0 && srcFrontX <= W) {
            float4 front = sampleWindowSharp(tex, u, u.win.xy + float2(srcFrontX, loc.y));
            if (front.a > 0.001) {
                float shade = 0.58 + 0.42 * cos(phi);
                front.rgb *= shade;
                outCol = over(outCol, front);
            }
        }
    }

    return outCol * endFade;
}
