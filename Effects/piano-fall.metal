// @name Piano Fall
// @name.zh 琴键滑落
// @author Folio
// @description Tall ivory-edged keys slip downward in a quick arpeggio.
// @description.zh 窗口分成镶着象牙色细边的琴键，随琶音的节奏依次滑落。
// @duration 0.70
// @padding 88
// @events close, quit, minimize
// @param keyWidth 54 32..90 1 Key width|琴键宽度

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0) return sampleWindow(tex, u, p);
    if (t >= 1.0) return float4(0.0);

    float2 uv = toWindowUV(u, p);
    if (uv.x < 0.0 || uv.x >= 1.0 || uv.y < 0.0) return float4(0.0);
    float n = clamp(round(u.win.z / (u.params.x * u.scale)), 5.0, 24.0);
    float key = floor(uv.x * n);
    float order = key / (n - 1.0);
    if (u.seed < 0.5) order = 1.0 - order;
    float delay = 0.36 * order + 0.065 * fmod(key, 2.0);
    float phase = remap01(t - delay, 0.0, 0.575);
    if (phase >= 1.0) return float4(0.0);

    // The upper tip accelerates into the lower tip as the key recedes.
    // Keep its lower tip inside the padded canvas throughout the stroke.
    float stroke = easeInQuad(phase);
    float height = 1.0 - 0.95 * stroke;
    float bottom = 1.0 + 68.0 * u.scale / u.win.w * stroke;
    float v = 1.0 + (uv.y - bottom) / height;
    if (v < 0.0 || v > 1.0) return float4(0.0);
    float x = fract(uv.x * n) - 0.5;
    float width = 1.0 - 0.25 * stroke;
    float side = (0.5 * width - abs(x)) * u.win.z / n;
    if (side <= 0.0) return float4(0.0);

    float2 src = float2((key + 0.5 + x / width) / n, v);
    float4 c = sampleWindowLevel(tex, u, fromWindowUV(u, src), -log2(height) * 0.65);
    float bevel = smoothstep(0.0, 0.32, phase);
    float edge = 1.0 - smoothstep(0.0, 2.0 * u.scale, side);
    float tip = 1.0 - smoothstep(0.0, 4.0 * u.scale, v * height * u.win.w);
    c.rgb *= 1.0 - bevel * (0.20 * v + 0.24 * edge * step(0.0, x));
    float rim = max(tip, edge * step(x, 0.0));
    c.rgb = mix(c.rgb, float3(1.0, 0.92, 0.74) * c.a, 0.8 * rim * bevel);
    return c * mix(1.0, smoothstep(0.0, 1.0, side), bevel)
             * (1.0 - smoothstep(0.55, 1.0, phase));
}
