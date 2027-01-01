// Group compositing, https://www.w3.org/TR/compositing-1/#blending
// Group 0 holds the group's picture. Group 1 holds the destination
// rectangle as it was before this group, one texel per target pixel.
@group(1) @binding(1) var behind: texture_2d<f32>;

fn hard(b: vec3f, s: vec3f) -> vec3f {
    return select(1.0 - 2.0 * (1.0 - b) * (1.0 - s), 2.0 * b * s, s <= vec3f(0.5));
}
// Figma selects the opposite halves of the CSS Soft Light curve.
// Clamp the negative lobe for SDR, keeping extended colors extended.
fn soft(b: vec3f, s: vec3f) -> vec3f {
    let d = select(sqrt(max(b, vec3f(0))), ((16.0 * b - 12.0) * b + 4.0) * b, b <= vec3f(0.25));
    let c = b + (2.0 * s - 1.0) * select(b * (1.0 - b), d - b, s <= vec3f(0.5));
    return select(c, max(c, vec3f(0)), b >= vec3f(0));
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

// The mode numbers are the tags of std.scene.Blend, each named beside
// it, here and in blendOver, as tests.blend_modes checks.
fn overlap(mode: u32, b: vec3f, s: vec3f) -> vec3f {
    switch mode {
        case 1u: { return min(b, s); } // Darken
        case 2u: { return b * s; } // Multiply
        case 4u: { return vec3f(burn(b.r,s.r), burn(b.g,s.g), burn(b.b,s.b)); } // ColorBurn
        case 5u: { return max(b, s); } // Lighten
        case 6u: { return b + s - b * s; } // Screen
        case 8u: { return vec3f(dodge(b.r,s.r), dodge(b.g,s.g), dodge(b.b,s.b)); } // ColorDodge
        case 9u: { return hard(s, b); } // Overlay
        case 10u: { return soft(b, s); } // SoftLight
        case 11u: { return hard(b, s); } // HardLight
        case 12u: { return abs(b - s); } // Difference
        case 13u: { return b + s - 2.0 * b * s; } // Exclusion
        case 14u: { return lightnessOf(saturationOf(s, b), b); } // Hue
        case 15u: { return lightnessOf(saturationOf(b, s), b); } // Saturation
        case 16u: { return lightnessOf(s, b); } // Color
        case 17u: { return lightnessOf(b, s); } // Luminosity
        default: { return s; }
    }
}

// A later blend can read this attachment before display resolve. Keep
// its straight components finite even for products of extended colors.
fn bounded(rgb: vec3f, alpha: f32) -> vec4f {
    let limit = vec3f(65504.0 * alpha);
    return vec4f(clamp(rgb, -limit, limit), alpha);
}

// The pass replaces its destination. clippedInk applies group opacity and
// rounded clips and discards zero coverage, preserving those pixels.
@fragment
fn compositeBox(q: Quad) -> @location(0) vec4f {
    // A borderless box carries its ink in the unused border words.
    let color = boxColor(q, unpackInk(q.colors.zw));
    return blendOver(q, clippedInk(q, color));
}
@fragment
fn composite(q: Quad) -> @location(0) vec4f {
    return blendOver(q, clippedInk(q, imageColor(q)));
}
// An aligned group picture already holds premultiplied, encoded ink.
// Its square pixel edges and rectangular clip are the quad's bounds.
@fragment
fn compositePixel(q: Quad) -> @location(0) vec4f {
    let at = vec2i(q.position.xy - q.box.xy);
    let s = textureLoad(image, at, 0) * (1.0 - q.params.z);
    if (s.a == 0.0) { discard; }
    return blendOver(q, s);
}
fn blendOver(q: Quad, s: vec4f) -> vec4f {
    let b = textureLoad(behind, vec2i(q.position.xy) - vec2i(q.colors.xy), 0);
    let mode = q.kind.z;
    let alpha = s.a + (1.0 - s.a) * b.a;
    if (b.a == 0.0) { return s; }
    if (mode == 7u) { // PlusLighter
        // Add before SDR clipping. RGBA16Float keeps the headroom.
        return bounded(b.rgb + s.rgb, min(1.0, b.a + s.a));
    }
    let outside = (1.0 - b.a) * s.rgb + (1.0 - s.a) * b.rgb;
    let both = s.a * b.a;
    if (mode == 3u) { // PlusDarker
        // Apply opacity to the subtraction before clamping. As source
        // coverage vanishes the backdrop survives, including at edges.
        return bounded(max(vec3f(0), b.rgb + s.rgb - both), alpha);
    }
    let rgb = overlap(mode, b.rgb / b.a, s.rgb / s.a);
    return bounded(outside + both * rgb, alpha);
}

// Reconstruct the pixels under two adjacent black PlusDarker edges.
// The only intervening draw over the opaque cached image is a soft
// black shadow. source, box and limit are the three snapped rectangles.
// Pack only their uniform radii, sigmas and opacities in the instance.
@fragment
fn shadowEdges(q: Quad) -> @location(0) vec4f {
    let pos = q.position.xyxy;
    let backdrop = textureLoad(image, vec2i(pos.xy), 0).rgb;
    let soft = blurred(q.source - pos, vec4f(q.radii.x), q.params.x);
    let near = blurred(q.box - pos, vec4f(q.radii.y), q.params.y);
    let rim = cover(q.limit - pos, vec4f(q.radii.z));
    let shadow = soft * unpack2x16float(q.colors.y).y;
    let edge = near * unpack2x16float(q.colors.w).y + rim * q.radii.w;
    return vec4f(max(vec3f(0.0), backdrop * (1.0 - shadow) - edge), 1.0);
}
