// @name Morning Dew
// @name.zh 晨露初霁
// @author Folio
// @description Three crystal dew drops bead along the window's top edge with crescent highlights, then evaporate delicately.
// @description.zh 三颗大小错落的晶莹晨露在窗口顶缘凝结折射月牙高光，随后轻盈收小消散。
// @duration 0.68
// @padding 30
// @events open
// @param radius 1 0.5..1.45 0.05 Dewdrop size|露珠大小

float4 effect(float2 p, constant Exit& u, texture2d<float> tex) {
    float t = u.progress;
    if (t <= 0.0 || t >= 1.0) return float4(0.0);

    float s = u.scale;
    float2 loc = p - u.win.xy;
    float W = u.win.z;

    // Dew drops sit exclusively along the top border band — skip the entire rest of the window in O(1)!
    if (loc.y < -28.0 * s || loc.y > 42.0 * s || loc.x < -14.0 * s || loc.x > W + 14.0 * s) {
        return float4(0.0);
    }

    // Divide horizontally into 3 disjoint zones so each pixel evaluates at most ONE dew drop (zero loops!).
    float uX = loc.x / max(W, 1.0);
    float dropX;
    float dropY;
    float baseR;
    float phase;
    if (uX < 0.40) {
        dropX = W * (0.20 + 0.04 * (u.seed - 0.5));
        dropY = 5.0 * s;
        baseR = 16.0 * s;
        phase = 0.00;
    } else if (uX < 0.70) {
        dropX = W * (0.54 + 0.05 * (u.seed - 0.5));
        dropY = 3.0 * s;
        baseR = 21.0 * s;
        phase = 0.07;
    } else {
        dropX = W * (0.82 + 0.04 * (u.seed - 0.5));
        dropY = 6.0 * s;
        baseR = 13.5 * s;
        phase = 0.14;
    }

    float lt = clamp((t - phase) / (1.0 - phase), 0.0, 1.0);
    if (lt <= 0.0 || lt >= 1.0) return float4(0.0);

    // Smooth bead formation then gentle shrinking evaporation.
    float radiusScale = easeOutBack(remap01(lt, 0.0, 0.30)) * (1.0 - easeInQuad(remap01(lt, 0.52, 1.0)));
    float R = baseR * clamp(radiusScale, 0.0, 1.15) * u.params.x;
    if (R < 0.6 * s) return float4(0.0);

    float2 d = loc - float2(dropX, dropY + 3.0 * s * easeInQuad(lt));
    float dist = length(d);
    if (dist > R + 4.0 * s) return float4(0.0);

    float env = sin(PI * lt);
    float2 q = d / max(R, 1e-4); // normalized unit disk coords

    // Soft cast shadow directly beneath the spherical drop.
    float shadowDist = length((d - float2(0.0, 2.2 * s)) / max(R, 1e-4));
    float shadow = (1.0 - smoothstep(0.65, 1.25, shadowDist)) * 0.24 * env;

    float4 col = premul(float3(0.06, 0.15, 0.15), shadow);

    // Inside the spherical water drop: analytic spherical normal creates crisp glass refraction & crescent glint.
    float inside = 1.0 - smoothstep(0.92, 1.05, dist / R);
    if (inside > 0.001) {
        float r2 = min(dot(q, q), 0.999);
        float nz = sqrt(1.0 - r2);
        // Dark teal refractive outer Fresnel rim + translucent cool aqua body.
        float oneMinusNz = 1.0 - nz;
        float rim = oneMinusNz * oneMinusNz;
        float3 bodyCol = mix(float3(0.72, 0.94, 0.93), float3(0.09, 0.42, 0.41), rim * 0.90);
        float bodyA = (0.30 + 0.62 * rim) * inside * env;

        // Off-center crescent specular highlight in upper-left quadrant of the sphere.
        float c1 = length(q - float2(-0.34, -0.32));
        float c2 = length(q - float2(-0.18, -0.18));
        float crescent = (1.0 - smoothstep(0.20, 0.36, c1)) * smoothstep(0.16, 0.32, c2);
        // Lower-right caustic bounce arc.
        float bounce = (1.0 - smoothstep(0.18, 0.46, length(q - float2(0.32, 0.38)))) * rim;

        col = over(premul(bodyCol, bodyA), col);
        col = over(premul(float3(1.0, 0.99, 0.94), clamp(crescent * 0.95 + bounce * 0.45, 0.0, 0.95) * inside * env), col);
    }

    return col;
}
