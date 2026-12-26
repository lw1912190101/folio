// @name Viewfinder
// @name.zh 取景对焦
// @author Folio
// @description Four crisp L-shaped viewfinder brackets glide inward from outside the corners and lock cleanly onto focus.
// @description.zh 四枚利落的 L 形相机取景对焦框从窗角外缘向内合拢锁定，停顿一瞬后轻盈隐去。
// @duration 0.54
// @padding 32
// @events open
// @param length 1 0.5..1.5 0.05 Corner length|取景框边长

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 c = windowCenter(u);
    float2 hs = u.win.zw * 0.5;
    float2 q = abs(p - c);

    // Four-way mirrored bracket corner glides inward from +24 pt outside to -16 pt inset, holds briefly at lock.
    float approach = easeOutCubic(remap01(t, 0.0, 0.56));
    float offsetPt = mix(24.0, -16.0, approach);
    float2 corner = hs + float2(offsetPt * s);

    // Fast reject outside the bracket corner region.
    float armLen = clamp(min(u.win.z, u.win.w) * 0.13, 22.0 * s, 38.0 * s) * u.params.x;
    if (q.x > corner.x + 7.0 * s || q.y > corner.y + 7.0 * s) return float4(0.0);
    if (q.x < corner.x - armLen - 7.0 * s && q.y < corner.y - armLen - 7.0 * s) return float4(0.0);

    // Crisp monochrome L-shaped viewfinder corner bracket (two orthogonal segments in mirrored space).
    float dH = sdSegment(q, float2(corner.x - armLen, corner.y), corner) / s;
    float dV = sdSegment(q, float2(corner.x, corner.y - armLen), corner) / s;
    float d = min(dH, dV);

    // Subtle dark backing stroke + crisp warm ivory core so brackets read vividly on BOTH white & dark windows.
    float outline = 1.0 - smoothstep(2.6, 3.8, d);
    float core    = 1.0 - smoothstep(1.5, 2.3, d);
    if (outline <= 0.001) return float4(0.0);

    // Envelope: quick entrance, crisp focus-lock plateau (0.50..0.74), clean fade out.
    float env = smoothstep(0.0, 0.14, t) * (1.0 - smoothstep(0.72, 1.0, t));
    // Subtle focus-lock coral-ivory flash around t = 0.58.
    float dLock = (t - 0.58) / 0.09;
    float lockPulse = exp(-dLock * dLock);

    float3 ink   = float3(0.08, 0.16, 0.16);
    float3 ivory = mix(float3(0.99, 0.94, 0.83), float3(1.0, 0.44, 0.28), 0.52 * lockPulse);

    float4 col = premul(ink, outline * 0.52 * env);
    col = over(premul(ivory, core * 0.90 * env), col);
    return col;
}
