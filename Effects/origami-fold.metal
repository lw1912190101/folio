// @name Origami Fold
// @name.zh 折纸折叠
// @author Folio
// @description Rigid two-axis paper fold: right half folds left, lower half folds up with shaded back-faces, then lifts away.
// @description.zh 真实双轴硬纸对折：右半页向左折、下半页向上折，带背面压暗光影，最后轻盈上移消散。
// @duration 0.78
// @padding 80
// @events close, quit, minimize
// @param intensity 1 0..2 0.05 Crease highlights|折痕高光

static inline bool origamiInsideWin(float2 rel, float2 hs, float corner, float s) {
    return sdRoundBox(rel, hs, corner) <= 1.0 * s;
}

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 c = windowCenter(u);
    float2 hs = u.win.zw * 0.5;

    float theta1 = PI * smoothstep(0.0, 0.46, t);
    float theta2 = PI * smoothstep(0.46, 0.80, t);
    float lift = smoothstep(0.74, 1.0, t);
    float fade = 1.0 - smoothstep(0.78, 1.0, t);

    // Undo final upward lift (48 pt).
    float2 q = p - c + float2(0.0, 48.0 * s * lift * lift);

    float c1 = cos(theta1), s1 = sin(theta1);
    float c2 = cos(theta2), s2 = sin(theta2);

    bool hit = false;
    float2 srcRel = float2(0.0);
    bool isBackface = false;
    float movingSin = 0.0;
    float castShadow = 0.0;

    // Candidate 2A: Moving bottom flap of Fold 2 (y > 0 folds up onto y <= 0).
    if (abs(c2) >= 0.002) {
        float yFromBottom = q.y / c2;
        if (yFromBottom > 0.0 && yFromBottom <= hs.y + 1.0 * s) {
            if (theta2 > PI * 0.5) {
                // Underside of the Fold-1 packet now faces the viewer (fixed left half, back-facing).
                if (q.x <= 0.0 && origamiInsideWin(float2(q.x, yFromBottom), hs, u.corner, s)) {
                    srcRel = float2(q.x, yFromBottom);
                    isBackface = true;
                    movingSin = s2;
                    hit = true;
                }
            } else {
                if (theta1 > PI * 0.5 && abs(c1) >= 0.002 && q.x < 0.0) {
                    float xM = q.x / c1;
                    if (xM > 0.0 && origamiInsideWin(float2(xM, yFromBottom), hs, u.corner, s)) {
                        srcRel = float2(xM, yFromBottom);
                        isBackface = true;
                        movingSin = max(s1, s2);
                        hit = true;
                    }
                }
                if (!hit && q.x <= 0.0 && origamiInsideWin(float2(q.x, yFromBottom), hs, u.corner, s)) {
                    srcRel = float2(q.x, yFromBottom);
                    isBackface = false;
                    movingSin = s2;
                    hit = true;
                }
                if (!hit && theta1 <= PI * 0.5 && abs(c1) >= 0.002 && q.x > 0.0) {
                    float xM = q.x / c1;
                    if (xM > 0.0 && origamiInsideWin(float2(xM, yFromBottom), hs, u.corner, s)) {
                        srcRel = float2(xM, yFromBottom);
                        isBackface = false;
                        movingSin = max(s1, s2);
                        hit = true;
                    }
                }
            }
        }
    }

    // Candidate 2B: Fixed top half (q.y <= 0) if not occluded by Fold 2's flipped bottom flap.
    if (!hit && q.y <= 0.0 && q.y >= -hs.y - 1.0 * s) {
        if (theta1 > PI * 0.5) {
            if (abs(c1) >= 0.002 && q.x < 0.0) {
                float xM = q.x / c1;
                if (xM > 0.0 && origamiInsideWin(float2(xM, q.y), hs, u.corner, s)) {
                    srcRel = float2(xM, q.y);
                    isBackface = true;
                    movingSin = s1;
                    hit = true;
                }
            }
            if (!hit && q.x <= 0.0 && origamiInsideWin(float2(q.x, q.y), hs, u.corner, s)) {
                srcRel = float2(q.x, q.y);
                isBackface = false;
                hit = true;
            }
        } else {
            if (q.x <= 0.0 && origamiInsideWin(float2(q.x, q.y), hs, u.corner, s)) {
                srcRel = float2(q.x, q.y);
                isBackface = false;
                hit = true;
            } else if (abs(c1) >= 0.002 && q.x > 0.0) {
                float xM = q.x / c1;
                if (xM > 0.0 && origamiInsideWin(float2(xM, q.y), hs, u.corner, s)) {
                    srcRel = float2(xM, q.y);
                    isBackface = false;
                    movingSin = s1;
                    hit = true;
                }
            }
        }
        if (hit && theta2 > 0.0) {
            // Cast shadow from Fold 2 onto the fixed top packet along the horizontal hinge.
            castShadow = max(castShadow, s2 * 0.24 * exp(-abs(q.y) / (28.0 * s)));
        }
    }

    if (!hit) return float4(0.0);

    // Unified vertical-hinge cast shadow across the entire fixed left half during Fold 1.
    if (t < 0.46 && q.x <= 0.0 && !isBackface) {
        castShadow = max(castShadow, 0.22 * s1 * exp(-abs(q.x) / (28.0 * s)));
    }

    float4 col = sampleWindowSharp(tex, u, c + srcRel);
    if (col.a <= 0.001) return float4(0.0);

    // Tactile paper shading: 22% darker back-face with warm paper tone & hinge shadow.
    if (isBackface) {
        float3 backTint = mix(col.rgb * 0.78, float3(0.96, 0.91, 0.81) * col.a * 0.78, 0.14);
        col.rgb = backTint * (1.0 - 0.14 * movingSin);
    } else {
        float shade = (1.0 + 0.07 * movingSin) * (1.0 - castShadow);
        col.rgb *= clamp(shade, 0.65, 1.10);
    }

    // Crisp crease highlight along the active hinge (2.2 pt falloff).
    float creaseX = exp(-abs(q.x) / (2.2 * s)) * s1 * 0.24;
    float creaseY = exp(-abs(q.y) / (2.2 * s)) * s2 * 0.24;
    col.rgb += float3(1.0, 0.96, 0.88) * (creaseX + creaseY) * col.a * u.params.x;

    return col * fade * canvasEdgeFade(u, p, 14.0 * s);
}
