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
struct Quad {
    @builtin(position) position: vec4f,
    @location(0) @interpolate(flat) box: vec4f,
    @location(1) @interpolate(flat) radii: vec4f,
    @location(2) @interpolate(flat) colors: vec4u,
    @location(3) @interpolate(flat) params: vec4f,
    @location(4) @interpolate(flat) source: vec4f,
    @location(5) @interpolate(flat) limit: vec4f,
    @location(6) @interpolate(flat) kind: vec4u,
};
@vertex
fn vs(@builtin(vertex_index) v: u32, @location(0) rect: vec4f, @location(1) box: vec4f, @location(2) radii: vec4f, @location(3) colors: vec4u, @location(4) params: vec4f, @location(5) source: vec4f, @location(6) limit: vec4f, @location(7) kind: vec4u) -> Quad {
    let x = (select(rect.x, rect.z, v == 1u || v == 4u || v == 5u) - screen.origin.x) * screen.scale;
    let y = (select(rect.y, rect.w, v == 2u || v == 3u || v == 5u) - screen.origin.y) * screen.scale;
    var q: Quad;
    q.position = vec4f(x / screen.size.x * 2.0 - 1.0, 1.0 - y / screen.size.y * 2.0, 0.0, 1.0);
    q.box = box;
    q.radii = radii;
    q.colors = colors;
    q.params = params;
    q.source = source;
    q.limit = limit;
    q.kind = kind;
    return q;
}
fn under(a: f32, b: f32, r: f32) -> f32 {
    let ya = sqrt(max((r - a) * (r + a), 0.0));
    let yb = sqrt(max((r - b) * (r + b), 0.0));
    let t = 2.0 * asin(min(length(vec2f(b - a, ya - yb)) / (2.0 * r), 1.0));
    let bow = select(t - sin(t), t * t * t * (1.0 - t * t * 0.05) / 6.0, t < 0.25);
    return (b - a) * (ya + yb) * 0.5 + r * r * bow * 0.5;
}
fn inside(lo: vec2f, hi: vec2f, r: f32) -> f32 {
    let a = clamp(sqrt(max((r - hi.y) * (r + hi.y), 0.0)), lo.x, hi.x);
    let b = clamp(sqrt(max((r - lo.y) * (r + lo.y), 0.0)), lo.x, hi.x);
    return (hi.y - lo.y) * (a - lo.x) + under(a, b, r) - lo.y * (b - a);
}
// Edges relative to the pixel centre retain coverage at either end of a wide box.
fn cover(edges: vec4f, radii: vec4f) -> f32 {
    let half = (edges.zw - edges.xy) * 0.5;
    let lo = max(vec2f(-0.5), edges.xy);
    let hi = min(vec2f(0.5), edges.zw);
    if (hi.x <= lo.x || hi.y <= lo.y) {
        return 0.0;
    }
    var area = (hi.x - lo.x) * (hi.y - lo.y);
    if (all(radii <= vec4f(0.0))) {
        return area;
    }
    for (var i = 0u; i < 4u; i++) {
        let r = min(radii[i], min(half.x, half.y));
        if (r <= 0.0) {
            continue;
        }
        let s = vec2f(select(-1.0, 1.0, i == 1u || i == 2u), select(-1.0, 1.0, i >= 2u));
        let c = select(edges.xy, edges.zw, s > vec2f(0.0)) - s * r;
        let u = (lo - c) * s;
        let v = (hi - c) * s;
        let near = max(min(u, v), vec2f(0.0));
        let far = min(max(u, v), vec2f(r));
        if (far.x <= near.x || far.y <= near.y) {
            continue;
        }
        area -= (far.x - near.x) * (far.y - near.y) - inside(near, far, r);
    }
    return clamp(area, 0.0, 1.0);
}
fn erf(x: f32) -> f32 {
    let a = abs(x);
    let t = 1.0 / (1.0 + 0.3275911 * a);
    let y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
    return sign(x) * y;
}
fn notch(a: f32, d: f32, r: f32, s: f32, k: f32) -> f32 {
    if (a < -3.5 * s || a > r + 3.5 * s) {
        return 0.0;
    }
    let t0 = max(d - 3.5 * s, 0.0);
    let t1 = min(d + 3.5 * s, r);
    if (t1 <= t0) {
        return 0.0;
    }
    var gl = array<vec2f, 5>(vec2f(-0.9061798459, 0.2369268851), vec2f(-0.5384693101, 0.4786286705), vec2f(0.0, 0.5688888889), vec2f(0.5384693101, 0.4786286705), vec2f(0.9061798459, 0.2369268851));
    let peak = r * 0.2928932188;
    var cut = array<f32, 4>(t0, clamp(min(d, peak), t0, t1), clamp(max(d, peak), t0, t1), t1);
    let base = erf(-a * k);
    var sum = 0.0;
    for (var j = 0u; j < 3u; j++) {
        let lo = cut[j];
        let hi = cut[j + 1u];
        if (hi <= lo) {
            continue;
        }
        var acc = 0.0;
        for (var i = 0u; i < 5u; i++) {
            let t = lo + (hi - lo) * (gl[i].x + 1.0) * 0.5;
            let m = select(r - sqrt(max(r * r - (r - t) * (r - t), 0.0)), t, t < peak);
            let e = (t - d) * k;
            acc += gl[i].y * exp(-e * e) * (erf((m - a) * k) - base);
        }
        sum += acc * (hi - lo);
    }
    return sum * k * 0.1410473959;
}
fn blurred(edges: vec4f, radii: vec4f, sigma: f32) -> f32 {
    let half = (edges.zw - edges.xy) * 0.5;
    let s = sqrt(sigma * sigma + 0.0833333333);
    let k = 0.7071067812 / s;
    let r = min(radii, vec4f(min(half.x, half.y)));
    let left = -edges.x;
    let right = edges.z;
    let top = -edges.y;
    let bottom = edges.w;
    var v = 0.25 * (erf(left * k) + erf(right * k)) * (erf(top * k) + erf(bottom * k));
    if (r.x > 0.0) {
        v -= notch(left, top, r.x, s, k) + notch(top, left, r.x, s, k);
    }
    if (r.y > 0.0) {
        v -= notch(right, top, r.y, s, k) + notch(top, right, r.y, s, k);
    }
    if (r.z > 0.0) {
        v -= notch(right, bottom, r.z, s, k) + notch(bottom, right, r.z, s, k);
    }
    if (r.w > 0.0) {
        v -= notch(left, bottom, r.w, s, k) + notch(bottom, left, r.w, s, k);
    }
    return clamp(v, 0.0, 1.0);
}
struct Axis {
    first: i32,
    n: u32,
    a: f32,
    b: f32,
    stride: f32,
};
fn axis(center: f32, step: f32, lo: f32, hi: f32) -> Axis {
    var s: Axis;
    s.a = clamp(center - step * 0.5, lo, hi);
    s.b = clamp(center + step * 0.5, lo, hi);
    if (s.b - s.a < 0.0001) {
        s.a = clamp(floor(center), floor(lo), max(floor(lo), ceil(hi) - 1.0));
        s.b = s.a + 1.0;
    }
    s.first = i32(floor(s.a));
    let count = i32(ceil(s.b)) - s.first;
    s.n = u32(clamp(count, 1, 16));
    s.stride = f32(max(count, 1)) / f32(s.n);
    return s;
}
fn texel(s: Axis, i: u32) -> i32 {
    return s.first + i32(f32(i) * s.stride);
}
fn weight(s: Axis, i: u32) -> f32 {
    if (s.stride > 1.0) {
        return 1.0;
    }
    let t = f32(s.first + i32(i));
    return max(min(s.b, t + 1.0) - max(s.a, t), 0.0);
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
fn shaded(q: Quad, fill: vec4f) -> vec4f {
    let kind = q.kind.x & 3u;
    let scale = screen.scale;
    let pos = q.position.xy + screen.origin * scale;
    let unit = pos / scale;
    var v = fill;
    if (kind == 3u) {
        let step = 1.0 / (scale * q.box.zw);
        v = fill * coverage(q.kind.z, (unit - q.box.xy) / q.box.zw, vec2f(step.x, 0.0), vec2f(0.0, step.y));
    } else if (kind == 0u && q.params.y > 0.0) {
        v = fill * blurred(q.box - pos.xyxy, q.radii * scale, q.params.y * scale);
    } else {
        var paint = fill;
        if (kind == 1u) {
            let at = q.source.xy + ((pos - q.box.xy) / scale) * q.source.zw;
            let ax = axis(at.x, q.source.z / scale, q.limit.x, q.limit.z);
            let ay = axis(at.y, q.source.w / scale, q.limit.y, q.limit.w);
            var sum = vec4f(0.0);
            var wx = 0.0;
            for (var i = 0u; i < ax.n; i++) {
                wx += weight(ax, i);
            }
            var wy = 0.0;
            for (var j = 0u; j < ay.n; j++) {
                let y = weight(ay, j);
                wy += y;
                for (var i = 0u; i < ax.n; i++) {
                    let t = textureLoad(image, vec2i(texel(ax, i), texel(ay, j)), 0);
                    sum += select(premultiply(t), t, (q.kind.x & 8u) != 0u) * (weight(ax, i) * y);
                }
            }
            if (wx * wy <= 0.0) { discard; }
            paint = sum / (wx * wy);
            // Pictures made by this painter are already encoded.
            if ((q.kind.x & 16u) == 0u) { paint = encoded(paint); }
        }
        let edges = q.box - pos.xyxy;
        let cov = cover(edges, q.radii * scale);
        let width = q.params.x * scale;
        var inner = cov;
        if (width > 0.0) {
            inner = min(cov, cover(edges + vec4f(width, width, -width, -width), max(q.radii * scale - vec4f(width), vec4f(0.0))));
        }
        let edge = unpackInk(q.colors.zw);
        v = (edge + paint * (1.0 - edge.a)) * (cov - inner) + paint * inner;
    }
    var inside = q.kind.y;
    for (var j = 0u; j < 2u && inside != 0u; j++) {
        let c = screen.rounds[(inside & 255u) - 1u];
        v *= cover(c.rect * scale - pos.xyxy, c.radii * scale);
        inside = inside >> 8u;
    }
    v *= 1.0 - q.params.z;
    if (v.a == 0.0) { discard; }
    if ((q.kind.x & 4u) != 0u) {
        let grey = dot(linear(v).rgb, vec3f(0.22897456, 0.69173852, 0.07928691)) * 0.5;
        v = encoded(vec4f(vec3f(grey), v.a));
    }
    return v;
}
fn unpackInk(words: vec2u) -> vec4f {
    let c = vec4f(unpack2x16float(words.x), unpack2x16float(words.y));
    return vec4f(encodeP3(c.rgb) * c.a, c.a);
}
fn ink(q: Quad) -> vec4f {
    return unpackInk(q.colors.xy);
}
@fragment
fn fs(q: Quad) -> @location(0) vec4f {
    return shaded(q, ink(q));
}
// The EDR drawable and the inspector consume premultiplied linear P3.
@fragment
fn present(q: Quad) -> @location(0) vec4f {
    let p = linear(textureLoad(image, vec2i(q.position.xy), 0));
    // Round before the attachment store. Truncation there can lose the
    // smallest binary16 sample on the trip through the transfer curve.
    return vec4f(unpack2x16float(pack2x16float(p.xy)), unpack2x16float(pack2x16float(p.zw)));
}
