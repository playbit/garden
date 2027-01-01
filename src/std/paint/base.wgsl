const CORNER_REACH = 1.308;
struct Round {
    rect: vec4f,
    radii: vec4f,
};
struct Screen {
    size: vec2f,
    scale: f32,
    pad: f32,
    origin: vec2f,
    rounds: array<Round, 23>,
};
@group(0) @binding(0) var<uniform> screen: Screen;
@group(0) @binding(1) var image: texture_2d<f32>;
// Instance data is the same at all six vertices. Either provoking vertex works.
struct Quad {
    @builtin(position) position: vec4f,
    @location(0) @interpolate(flat, either) box: vec4f,
    @location(1) @interpolate(flat, either) radii: vec4f,
    @location(2) @interpolate(flat, either) colors: vec4u,
    @location(3) @interpolate(flat, either) params: vec4f,
    @location(4) @interpolate(flat, either) source: vec4f,
    @location(5) @interpolate(flat, either) limit: vec4f,
    @location(6) @interpolate(flat, either) kind: vec4u,
};
// A clip cannot cut this quad if it is inside the rectangle and
// between the corners on either axis. Leave a pixel for partial
// coverage and rounding. Use the whole raster quad, including blur.
fn clipForQuad(id: u32, bounds: vec4f) -> u32 {
    if (id == 0u) { return 0u; }
    let c = screen.rounds[id - 1u];
    let edges = c.rect * screen.scale;
    let gap = min(bounds.xy - edges.xy, edges.zw - bounds.zw);
    let r = max(max(c.radii.x, c.radii.y), max(c.radii.z, c.radii.w)) * screen.scale;
    if (min(gap.x, gap.y) >= 1.0 && max(gap.x, gap.y) >= 1.0 + CORNER_REACH * r) {
        return 0u;
    }
    return id;
}
@vertex
fn vs(@builtin(vertex_index) v: u32, @location(0) rect: vec4f, @location(1) box: vec4f, @location(2) radii: vec4f, @location(3) colors: vec4u, @location(4) params: vec4f, @location(5) source: vec4f, @location(6) limit: vec4f, @location(7) kind: vec4u) -> Quad {
    let local = (rect - screen.origin.xyxy) * screen.scale;
    let x = select(local.x, local.z, v == 1u || v == 4u || v == 5u);
    let y = select(local.y, local.w, v == 2u || v == 3u || v == 5u);
    var q: Quad;
    q.position = vec4f(x / screen.size.x * 2.0 - 1.0, 1.0 - y / screen.size.y * 2.0, 0.0, 1.0);
    q.box = box;
    q.radii = radii;
    q.colors = colors;
    q.params = params;
    q.source = source;
    q.limit = limit;
    q.kind = kind;
    if (kind.y != 0u) {
        let bounds = local + (screen.origin * screen.scale).xyxy;
        let inner = clipForQuad(kind.y & 255u, bounds);
        let outer = clipForQuad(kind.y >> 8u, bounds);
        q.kind.y = select(inner | (outer << 8u), outer, inner == 0u);
    }
    return q;
}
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

// Wire colors and filtered image samples are linear. Encode the
// straight color before applying coverage or any opacity.
fn encoded(p: vec4f) -> vec4f {
    if (p.a == 0.0) { return vec4f(0); }
    return vec4f(encodeP3(p.rgb / p.a) * p.a, p.a);
}
fn linear(p: vec4f) -> vec4f {
    if (p.a == 0.0) { return vec4f(0); }
    return vec4f(clamp(decodeP3(p.rgb / p.a) * p.a, vec3f(-65504), vec3f(65504)), p.a);
}
fn premultiply(c: vec4f) -> vec4f {
    return vec4f(c.rgb * c.a, c.a);
}
// A large, fully covered portion of an ordinary fill. Its color is
// constant across the quad, including the transfer curve and opacity.
struct Fill {
    @builtin(position) position: vec4f,
    @location(0) @interpolate(flat, either) color: vec4f,
};
@vertex
fn fillVertex(@builtin(vertex_index) v: u32, @location(0) rect: vec4f,
              @location(3) colors: vec4u, @location(4) params: vec4f) -> Fill {
    let local = (rect - screen.origin.xyxy) * screen.scale;
    let x = select(local.x, local.z, v == 1u || v == 4u || v == 5u);
    let y = select(local.y, local.w, v == 2u || v == 3u || v == 5u);
    return Fill(vec4f(x / screen.size.x * 2.0 - 1.0, 1.0 - y / screen.size.y * 2.0, 0.0, 1.0),
                unpackInk(colors.xy) * (1.0 - params.z));
}
@fragment
fn fillInterior(q: Fill) -> @location(0) vec4f {
    return q.color;
}
fn unpackInk(words: vec2u) -> vec4f {
    let c = vec4f(unpack2x16float(words.x), unpack2x16float(words.y));
    return vec4f(encodeP3(c.rgb) * c.a, c.a);
}
fn ink(q: Quad) -> vec4f {
    return unpackInk(q.colors.xy);
}
// A shared canvas drawn at native resolution, inside both the
// box and its clips. The source is premultiplied linear P3.
@fragment
fn canvasPixel(q: Quad) -> @location(0) vec4f {
    let at = q.position.xy + screen.origin - q.box.xy;
    return encoded(textureLoad(image, vec2i(at), 0)) * (1.0 - q.params.z);
}
// The blend patch is aligned to the destination's pixel grid. It
// preserves the encoded texels, with no filtering or color conversion.
@fragment
fn copyPatch(q: Quad) -> @location(0) vec4f {
    return textureLoad(image, vec2i(q.source.xy) + vec2i(q.position.xy), 0);
}
// The EDR drawable and the inspector consume premultiplied linear P3.
@fragment
fn present(q: Quad) -> @location(0) vec4f {
    let p = linear(textureLoad(image, vec2i(q.position.xy - q.source.xy), 0));
    // Round before the attachment store. Truncation there can lose the
    // smallest binary16 sample on the trip through the transfer curve.
    return vec4f(unpack2x16float(pack2x16float(p.xy)), unpack2x16float(pack2x16float(p.zw)));
}
