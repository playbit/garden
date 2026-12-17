// Group compositing, https://www.w3.org/TR/compositing-1/#blending
// Group 0 holds the group's picture. Group 1 holds the destination
// rectangle as it was before this group, one texel per target pixel.
@group(1) @binding(1) var behind: texture_2d<f32>;

// Extended Display P3. Mirror the transfer curve about zero.
fn encodeP3(x: vec3f) -> vec3f {
    let a = abs(x);
    let encoded = select(sign(x) * (1.055 * pow(a, vec3f(1.0 / 2.4)) - 0.055),
                         12.92 * x, a <= vec3f(0.0031308));
    // The subtraction can round white down and miss Burn's white case.
    return select(encoded, x, a == vec3f(1));
}
fn decodeP3(x: vec3f) -> vec3f {
    let a = abs(x);
    return select(sign(x) * pow((a + 0.055) / 1.055, vec3f(2.4)),
                  x / 12.92, a <= vec3f(0.04045));
}

fn hard(b: vec3f, s: vec3f) -> vec3f {
    return select(1.0 - 2.0 * (1.0 - b) * (1.0 - s), 2.0 * b * s, s <= vec3f(0.5));
}
fn soft(b: vec3f, s: vec3f) -> vec3f {
    let d = select(sqrt(max(b, vec3f(0))), ((16.0 * b - 12.0) * b + 4.0) * b, b <= vec3f(0.25));
    return b + (2.0 * s - 1.0) * select(d - b, b * (1.0 - b), s <= vec3f(0.5));
}
// Extend the endpoints past the singularities for wide gamut and EDR.
fn dodge(b: f32, s: f32) -> f32 {
    if (b <= 0.0) { return 0.0; }
    if (s >= 1.0) { return 1.0; }
    return min(1.0, b / (1.0 - s));
}
fn burn(b: f32, s: f32) -> f32 {
    if (b >= 1.0) { return 1.0; }
    if (s <= 0.0) { return 0.0; }
    return 1.0 - min(1.0, (1.0 - b) / s);
}

fn lowChannel(x: vec3f) -> f32 { return min(x.x, min(x.y, x.z)); }
fn highChannel(x: vec3f) -> f32 { return max(x.x, max(x.y, x.z)); }
fn luminosity(x: vec3f) -> f32 { return dot(x, vec3f(0.30, 0.59, 0.11)); }
fn saturationOf(x: vec3f, reference: vec3f) -> vec3f {
    let span = highChannel(x) - lowChannel(x);
    if (span == 0.0) { return vec3f(0); }
    return (x - lowChannel(x)) / span * (highChannel(reference) - lowChannel(reference));
}
fn lightnessOf(x: vec3f, reference: vec3f) -> vec3f {
    let l = luminosity(reference);
    var c = x + (l - luminosity(x));
    let lo = lowChannel(c);
    let hi = highChannel(c);
    if (lo < 0.0 && l > lo) { c = l + (c - l) * (l / (l - lo)); }
    if (hi > 1.0 && hi > l) { c = l + (c - l) * ((1.0 - l) / (hi - l)); }
    return c;
}

// SCENE_BLEND_* in cell/scene.h. Only the overlap term uses this curve.
fn overlap(mode: u32, b: vec3f, s: vec3f) -> vec3f {
    switch mode {
        case 1u: { return min(b, s); }
        case 2u: { return b * s; }
        case 4u: { return vec3f(burn(b.r,s.r), burn(b.g,s.g), burn(b.b,s.b)); }
        case 5u: { return max(b, s); }
        case 6u: { return b + s - b * s; }
        case 8u: { return vec3f(dodge(b.r,s.r), dodge(b.g,s.g), dodge(b.b,s.b)); }
        case 9u: { return hard(s, b); }
        case 10u: { return soft(b, s); }
        case 11u: { return hard(b, s); }
        case 12u: { return abs(b - s); }
        case 13u: { return b + s - 2.0 * b * s; }
        case 14u: { return lightnessOf(saturationOf(s, b), b); }
        case 15u: { return lightnessOf(saturationOf(b, s), b); }
        case 16u: { return lightnessOf(s, b); }
        case 17u: { return lightnessOf(b, s); }
        default: { return s; }
    }
}

// The pass replaces its destination. shaded applies group opacity and
// rounded clips and discards zero coverage, preserving those pixels.
@fragment
fn composite(q: Quad) -> @location(0) vec4f {
    let s = shaded(q, vec4f(0));
    let b = textureLoad(behind, vec2i(q.position.xy) - vec2i(q.colors.xy), 0);
    let mode = q.kind.z;
    let alpha = s.a + (1.0 - s.a) * b.a;
    if (mode == 7u) { return vec4f(b.rgb + s.rgb, min(1.0, b.a + s.a)); }
    if (b.a == 0.0) { return s; }
    let outside = (1.0 - b.a) * s.rgb + (1.0 - s.a) * b.rgb;
    let both = s.a * b.a;
    if (mode == 3u) {
        // Plus Darker subtracts one in the overlap alone. Subtracting
        // the union alpha also erases the uncovered part of edge pixels.
        return vec4f(max(outside, b.rgb + s.rgb - both), alpha);
    }
    let rgb = overlap(mode, encodeP3(b.rgb / b.a), encodeP3(s.rgb / s.a));
    return vec4f(outside + both * decodeP3(rgb), alpha);
}
