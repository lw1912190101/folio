// @name Drypoint
// @name.zh 干刻
// @author Folio
// @description An etching needle sweeps diagonally across the window, carving crisp ivory grooves with intaglio burr.
// @description.zh 铜版干刻针斜向划过窗口，刻出带单侧墨色毛刺的象牙色斜排线后轻盈隐去。
// @duration 0.65
// @padding 16
// @events close, quit, minimize
// @param spacing 13 8..28 1 Groove spacing|刻线间距

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return float4(0.0);

    float E = smoothstep(0.0, 1.0, t);
    float sweep = mix(-0.072, 1.072, E);
    float d = 0.72 * uv.x + 0.28 * uv.y - sweep;

    if (d < -0.068) return float4(0.0);

    float4 orig = sampleWindow(tex, u, p);
    if (orig.a <= 0.001) return float4(0.0);
    if (d > 0.068) return orig;

    // Soft etching front boundary.
    float keep = smoothstep(-0.015, 0.015, d);
    float4 col = orig * keep;

    // Bold, crisp 13 pt drypoint needle grooves in window-local coords with signed one-sided intaglio burr.
    float band = smoothstep(0.065, 0.014, abs(d));
    if (band > 0.001) {
        float s = u.scale;
        float2 locPt = (p - u.win.xy) / s;
        float hatchCoord = locPt.x + 0.35 * locPt.y;
        float x = (fract(hatchCoord / u.params.x) - 0.5) * u.params.x;

        // Ivory etched needle groove + one-sided dark copperplate ink burr offset by +2.3 pt.
        float stroke = 1.0 - smoothstep(1.2, 1.7, abs(x));
        float burr   = 1.0 - smoothstep(0.8, 1.3, abs(x - 2.3));
        float grain  = 0.84 + 0.16 * noise(locPt / 11.0 + u.seed * 23.0);

        float3 ivory = float3(1.000, 0.945, 0.839);
        float3 ink   = float3(0.100, 0.145, 0.155);

        float burrA   = burr * band * 0.75 * orig.a;
        float strokeA = stroke * band * grain * 0.95 * orig.a;
        col = over(premul(ink, burrA), col);
        col = over(premul(ivory, strokeA), col);
    }

    return col;
}
