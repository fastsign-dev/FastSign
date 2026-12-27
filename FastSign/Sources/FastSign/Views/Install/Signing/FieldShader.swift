/// The Metal code for the signing animation. It's a string because I build on Linux, and there's no Metal compiler
/// there, so your phone compiles it. The two structs have to match the ones in FieldRenderer.swift.
///
/// Everything's in points on the tilted icon. Up is straight up on the screen, so lifting a dot just changes its y.
enum FieldShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 view;     // width, height, pixels per point, time
        float4 place;    // centre x, centre y, side of the icon, points along one side
        float4 wave;     // front, how much of the icon is solid, swell, drain
        float4 fill;     // how far the download has filled, its soft edge, 1 in light mode
        float4 tint;
        float4 rim;      // progress, opacity, length of the arc in sides, 1 when failed
        float4 show;     // opacity of the solid icon and of the points
    };
    struct Cell { float4 at; uint top; uint loose; uint pad0; uint pad1; };   // at: u, v, turn in the download, biggest it can be while it's loose

    constant float2x2 plane = float2x2(float2(1.08, -0.28), float2(0.49, 0.67));
    constant float det = 1.08 * 0.67 + 0.28 * 0.49;
    constant float waveWidth = 0.3, dotSize = 0.6, pipSize = 0.17;

    static float4 ndc(float2 p, constant Uniforms &u) {
        return float4(p.x / u.view.x * 2 - 1, 1 - p.y / u.view.y * 2, 0, 1);
    }
    static float2 corner(uint i) { return float2(i & 1, i >> 1); }
    static float3 grey(float3 c) { return float3(dot(c, float3(0.3, 0.59, 0.11)) * 0.52 + 0.075); }
    static float3 drained(float3 c, float k) { return mix(c, grey(c), k); }
    static float noise(float2 p) { return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715)))) - 0.5; }

    // How one column of points stands while the wave goes through it.
    struct Column { float height, size, depth, shine, shade; };
    static Column column(float x, float most, constant Uniforms &u) {
        float k = u.place.z / 118, a = saturate((u.wave.x - x) / waveWidth), e = a * a * (3 - 2 * a);
        float crest = sin(M_PI_F * saturate((a - 0.4) / 0.6));
        Column c;
        c.height = 23 * k * (e + 0.13 * crest * crest);
        // Held up by the classic signer, the wave laps at the points in front of it.
        float ahead = x - u.wave.x;
        if (u.wave.z > 0) {
            float lap = 0.5 + 0.5 * sin(ahead * 34 - u.view.w * 3.4);
            c.height += u.wave.z * k * 2.6 * lap * exp(-abs(ahead + 0.06) * 7);
        }
        c.size = mix(min(dotSize, most), 1.05, saturate(a * 1.6));
        c.depth = 9 * k * e;
        float s = sin(M_PI_F * saturate((a - 0.25) / 0.75));
        c.shine = s > 0.05 ? s * 0.2 : 0;
        // The slope faces away from the light, which is all that shows the wave on a white icon.
        c.shade = 1 - 0.6 * a * (1 - a);
        return c;
    }

    struct Flat { float4 position [[position]]; float4 colour; };
    fragment float4 flatFragment(Flat in [[stage_in]]) { return in.colour; }

    vertex Flat cellVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &u [[buffer(0)]],
                           constant Cell *cells [[buffer(1)]]) {
        Cell c = cells[iid];
        Flat out;
        out.position = float4(2, 2, 0, 1);
        out.colour = float4(0);
        if (c.at.x < u.wave.y) return out;           // solid already
        float3 loose = unpack_unorm4x8_to_float(c.loose).rgb, top = unpack_unorm4x8_to_float(c.top).rgb;
        float size, height = 0, alpha = 1;
        float3 colour;
        float here = saturate((u.fill.x - c.at.z) / u.fill.y);
        Column w = column(c.at.x, c.at.w, u);
        if (c.at.x >= u.wave.x) {
            size = min(mix(pipSize, dotSize, here), c.at.w);
            colour = mix(float3(1), loose, here);
            alpha = mix(0.34, 1.0, here);
            height = w.height * here;
        } else {
            size = w.size;
            height = w.height;
            colour = mix(loose, top, smoothstep(0.62, 0.82, size));
            colour = mix(colour, float3(1), w.shine) * w.shade;
        }
        float side = u.place.z;
        float2 p = (c.at.xy - 0.5) * side + (corner(vid) - 0.5) * side / u.place.w * size;
        out.position = ndc(u.place.xy + plane * p - float2(0, height), u);
        out.colour = float4(drained(colour, u.wave.w), 1) * alpha * u.show.y;
        return out;
    }

    // The cut faces under the wave: each point on the icon's outline, a few times on its way down.
    vertex Flat wallVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Uniforms &u [[buffer(0)]],
                           constant Cell *cells [[buffer(1)]]) {
        Cell c = cells[iid / 10];
        float layer = float(iid % 10) / 10;
        Flat out;
        out.position = float4(2, 2, 0, 1);
        out.colour = float4(0);
        if (c.at.x < u.wave.y || c.at.x >= u.wave.x) return out;
        Column w = column(c.at.x, c.at.w, u);
        if (w.depth < 0.8) return out;
        float side = u.place.z;
        float2 p = (c.at.xy - 0.5) * side + (corner(vid) - 0.5) * side / u.place.w * w.size;
        out.position = ndc(u.place.xy + plane * p - float2(0, w.height - w.depth * (1 - layer)), u);
        float3 colour = unpack_unorm4x8_to_float(c.top).rgb * mix(0.56, 0.74, layer);
        out.colour = float4(drained(colour, u.wave.w), 1) * u.show.y;
        return out;
    }

    struct Quad { float4 position [[position]]; float2 uv; float2 from; };
    // 0: the light pooled under everything. 1: the glass. 2: the solid icon, held above it.
    vertex Quad quadVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]], constant uint &kind [[buffer(1)]]) {
        float side = u.place.z, k = side / 118;
        float2 size = kind == 0 ? float2(300, 150) * k : float2(1.7, 1.2) * side;
        float2 centre = u.place.xy + float2(0, kind == 0 ? 9 * k : kind == 1 ? 1.5 * k : -23 * k);
        Quad out;
        out.uv = corner(vid);
        out.from = (out.uv - 0.5) * size;
        out.position = ndc(centre + out.from, u);
        return out;
    }
    fragment float4 poolFragment(Quad in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float r = min(length((in.uv - 0.5) * 2), 1.0);
        float a = (u.fill.z > 0.5 ? 0.3 : 0.46) * (cos(M_PI_F * r) + 1) / 2 * (1 - r * 0.35);
        float3 c = mix(u.tint.rgb, float3(0.505), u.wave.w);
        return float4(c * a, a) + noise(in.position.xy) / 255;
    }
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_zero);
    fragment float4 plateFragment(Quad in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                                  texture2d<float> colour [[texture(0)]], texture2d<float> plain [[texture(1)]]) {
        return mix(colour.sample(smooth, in.uv, bias(-0.6)), plain.sample(smooth, in.uv, bias(-0.6)), u.wave.w);
    }
    fragment float4 iconFragment(Quad in [[stage_in]], constant Uniforms &u [[buffer(0)]], texture2d<float> icon [[texture(0)]]) {
        float along = (0.67 * in.from.x - 0.49 * in.from.y) / det / u.place.z + 0.5;
        float4 c = icon.sample(smooth, in.uv, bias(-0.6));
        if (u.wave.y < 1 && along > u.wave.y + 0.6 / u.place.w) discard_fragment();   // on under the first column of points
        c.rgb = mix(c.rgb, float3(dot(c.rgb, float3(0.3, 0.59, 0.11)) * 0.52 + 0.075 * c.a), u.wave.w);
        return c * u.show.x;
    }

    // iOS's own progress, along the front edge of the glass from left to right.
    // The glass looks thinner towards both sides until there's nothing left of it, and so does the line.
    struct Rim { float4 position [[position]]; float along; float across; float reach; };
    vertex Rim rimVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]], constant float4 *line [[buffer(1)]],
                         constant float *lengths [[buffer(2)]]) {
        float4 v = line[vid / 2];                    // place and outward direction, for a side of 1
        float side = u.place.z, k = side / 118, out = vid & 1 ? 3.0 : -3.0;
        Rim r;
        r.position = ndc(u.place.xy + float2(0, 1.5 * k) + v.xy * side + v.zw * out, u);
        r.along = lengths[vid / 2] * side;
        r.across = out;
        r.reach = min(1.5, 1.5 * k * max(v.w, 0.0));
        return r;
    }
    fragment float4 rimFragment(Rim in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float whole = u.rim.z * u.place.z, light = u.fill.z, px = 1 / u.view.z;
        float2 q = float2(in.along, in.across);
        float track = length(q - float2(clamp(q.x, 0.0, whole), 0)), run = length(q - float2(clamp(q.x, 0.0, whole * u.rim.x), 0));
        float3 tint = mix(u.tint.rgb, float3(0.505), u.rim.w);
        float4 under = light > 0.5 ? float4(tint * 0.26, 1) : float4(0.16);
        float3 over = light > 0.5 ? mix(mix(tint, float3(1), 0.12), float3(0.67), u.rim.w) : float3(1);
        float tip = saturate(in.reach * 2);
        float4 c = under * (1 - smoothstep(in.reach - px, in.reach + px, track)) * tip;
        float a = u.rim.x > 0.002 ? (1 - smoothstep(in.reach - px, in.reach + px, run)) * tip : 0;
        return (float4(over * a, a) + c * (1 - a)) * u.rim.y;
    }
    """
}
