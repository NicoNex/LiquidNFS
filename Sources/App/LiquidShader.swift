/// Compiled when the app runs, so building it needs no Metal toolchain.
///
/// The liquid is drawn as Liquid Glass: a signed distance field gives the thickness of the body, its rounded
/// rim bends whatever is behind it, each colour by a slightly different amount, and light catches the edge.
///
/// Two passes: what is behind the liquid is soft, so it's painted once into a small texture, and bending it is then
/// only a matter of reading that texture in the wrong place.
let liquidShader = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 size;      // points
    float2 pointer;   // points
    float time, level, energy, lean;
    float headroom, pull, slosh, saturation;
    float4 deep, body, bright;
};

struct Point { float4 position [[position]]; float2 uv; };

vertex Point liquidVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}

// What the liquid looks onto: a dark room with slow, large, soft lights. Glass needs something to bend.
static float3 room(float2 p, constant Uniforms &u) {
    float2 q = p / u.size.y;
    float wide = u.size.x / u.size.y;
    float3 c = mix(u.deep.rgb * 1.5 + u.body.rgb * 0.12, u.deep.rgb * 0.7, q.y);
    float t = u.time * 0.12;
    float3 warm = mix(u.bright.rgb, u.bright.brg, 0.22);
    for (int i = 0; i < 4; i++) {
        float k = float(i);
        float2 at = float2(wide * (0.14 + 0.25 * k) + sin(t * 1.3 + k * 2.1) * 0.14, 0.52 + cos(t + k * 1.7) * 0.22);
        float r = 0.22 + 0.06 * sin(k * 3.7);
        float d = length(q - at);
        float3 tint = (i % 2 == 0) ? u.bright.rgb : warm;
        c += tint * exp(-d * d / (r * r)) * 0.30;                             // glow
        c += tint * smoothstep(r * 0.80, r * 0.38, d) * 0.20 * smoothstep(0.1, 0.7, q.y); // a firmer core, for the rim to distort
    }
    // Ribbons of light crossing the waterline: where they meet the glass you see it bend.
    for (int i = 0; i < 5; i++) {
        float k = float(i);
        float s = q.x + (q.y - 0.5) * (0.75 + 0.12 * k) - wide * (0.12 + 0.21 * k) - sin(t * 0.9 + k * 1.3) * 0.16 - sin(q.y * 3 + t * 2 + k) * 0.05;
        float w = 0.035 + 0.030 * fract(k * 0.618);
        float ribbon = smoothstep(w, w * 0.35, abs(s)) + exp(-abs(s) * 9) * 0.35;
        c += mix(u.bright.rgb, float3(1), 0.25) * ribbon * 0.30 * smoothstep(0.08, 0.55, q.y);
    }
    return c;
}

// Light focused by the waves.
static float caustics(float2 p, float t) {
    float2 q = fmod(p * 0.016, 6.2831853) - 250.0, i = q;
    float c = 1.0;
    for (int n = 0; n < 4; n++) {
        float s = t * (1.0 - 3.0 / float(n + 1));
        i = q + float2(cos(s - i.x) + sin(s + i.y), sin(s - i.y) + cos(s + i.x));
        c += 1.0 / length(float2(q.x / (sin(i.x + s) / 0.005), q.y / (cos(i.y + s) / 0.005)));
    }
    c = 1.17 - pow(c / 4.0, 1.4);
    return pow(abs(c), 8.0);
}

// Alpha carries the caustics: just as soft, and the dearest thing here to compute.
fragment float4 roomFragment(Point in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float2 p = in.uv * u.size;
    return float4(room(p, u), caustics(p, u.time * 0.45));
}

static float smoothMin(float a, float b, float k) {
    float h = saturate(0.5 + 0.5 * (b - a) / k);
    return mix(b, a, h) - k * h * (1 - h);
}

static float surface(float x, constant Uniforms &u) {
    float swell = min(15.0, u.size.y * 0.04) * u.energy;
    float top = u.size.y - u.level * (u.size.y - u.headroom);
    float near = (x - u.pointer.x) / 85.0;
    return top + sin(x / 135 + u.time * 0.9) * swell + sin(x / 61 - u.time * 1.4) * swell * 0.38
        + (x - u.size.x / 2) * (u.lean + u.slosh) - exp(-near * near) * u.pull;
}

// Negative inside the liquid. Drops leave the surface, hang, and melt back into it.
static float liquid(float2 p, constant Uniforms &u, constant float4 *beads) {
    float d = surface(p.x, u) - p.y;
    float top = u.size.y - u.level * (u.size.y - u.headroom);
    if (p.y > top + 150) return d; // no drop reaches this deep
    for (int i = 0; i < 4; i++) {
        d = smoothMin(d, length(p - beads[i].xy) - beads[i].z, 26);
    }
    return d;
}

fragment float4 liquidFragment(Point in [[stage_in]], constant Uniforms &u [[buffer(0)]], constant float4 *beads [[buffer(1)]], texture2d<float> behind [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 p = in.uv * u.size;
    float d = liquid(p, u, beads);
    float3 outside = behind.sample(smooth, in.uv).rgb;
    outside *= 1 - 0.35 * exp(-max(d, 0.0) / 16);               // the liquid's shadow
    outside += u.bright.rgb * 0.08 * exp(-max(d, 0.0) / 34);   // and the light it throws back

    float3 color = outside;
    if (d < 1) {
        float2 e = float2(4, 0);
        const float bezel = 74;
        float2 n = 0;
        // Away from the rim nothing bends, and that is most of the liquid.
        if (d > -bezel) n = float2(liquid(p + e.xy, u, beads) - liquid(p - e.xy, u, beads), liquid(p + e.yx, u, beads) - liquid(p - e.yx, u, beads));
        n /= max(length(n), 2 * e.x); // shrinks to nothing at the heart of a drop, where no edge is nearer than another

        // Thickest just inside the rim: flat glass in the middle, a strong lens at the edge.
        float inward = saturate(-d / bezel);
        float bend = pow(1 - inward, 2.4);
        float2 wobble = float2(sin(p.y / 38 + u.time * 1.1), cos(p.x / 46 - u.time * 0.9)) * 5 * u.energy;
        float2 offset = -n * bend * 165 + wobble;
        float3 seen = float3(behind.sample(smooth, (p + offset * 0.80) / u.size).r, behind.sample(smooth, (p + offset) / u.size).g, behind.sample(smooth, (p + offset * 1.22) / u.size).b);

        float depth = saturate((p.y - surface(p.x, u)) / max(u.size.y * 0.75, 1.0));
        float3 water = mix(mix(u.bright.rgb, u.body.rgb, 0.40), u.body.rgb * 0.8 + u.deep.rgb * 0.2, smoothstep(0.0, 0.85, depth));
        float3 inside = mix(seen * (0.75 + u.bright.rgb * 0.5), water, 0.30 + 0.34 * depth);
        if (depth < 0.95) inside += u.bright.rgb * behind.sample(smooth, (p + offset * 0.5) / u.size).a * 0.32 * (1 - depth) * u.energy;

        // Bubbles: tiny lenses.
        for (int i = 4; i < 16; i++) {
            float2 at = beads[i].xy;
            float r = beads[i].z;
            float2 v = p - at;
            float b = length(v) / r;
            if (b < 1.2 && u.energy > 0.2) {
                float edge = smoothstep(1.15, 0.95, b);
                float rim = pow(saturate(b), 4) * 0.55 + pow(saturate(dot(v / r, float2(-0.6, -0.7))), 6) * 0.7;
                inside += edge * rim * (u.bright.rgb * 0.5 + 0.35);
            }
        }

        // Light comes from the top left and leans with the device; its answer shows on the far side.
        float2 light = normalize(float2(-0.55 + u.lean * 2, -0.85));
        float hard = pow(1 - saturate(-d / 2.6), 2);
        float soft = pow(1 - saturate(-d / 26.0), 3);
        float facing = dot(n, light);
        inside += hard * (0.18 + 0.85 * pow(saturate(facing), 2) + 0.5 * pow(saturate(-facing), 3));
        inside += soft * u.bright.rgb * (0.08 + 0.20 * saturate(facing));
        color = mix(outside, inside, smoothstep(0.75, -0.75, d));
    }
    color = mix(float3(dot(color, float3(0.2126, 0.7152, 0.0722))), color, u.saturation);
    // Dither: big soft gradients band without it.
    color += (fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255;
    return float4(color, 1);
}
"""
