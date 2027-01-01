const CORNER_REACH = 1.308;
// The bits of a quad's kind.x, as std.paint writes them: which quad it is
// in the low two (std.paint.QuadKind), then its flags. FLAG_ENCODED_BIT
// is what std.paint.FLAG_ENCODED has beside FLAG_PREMULTIPLIED.
// tests.paint_kinds checks each against std.paint.
const QUAD_KIND_BITS = 3u;
const ImageQuad = 1u;
const OutlineQuad = 3u;
const FLAG_DIM = 4u;
const FLAG_PREMULTIPLIED = 8u;
const FLAG_ENCODED_BIT = 16u;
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
// Each end of a side gets room in proportion to its radius. A side
// filled by its two radii has no straight edge to ease into.
fn reach(size: vec2f, r: vec4f, i: u32) -> vec2f {
    let other = vec2f(r[i ^ 1u], r[i ^ 3u]);
    // Subtracting rounded edges can leave a few ulps of space on a disc.
    let room = size / (other + vec2f(r[i]));
    return r[i] * select(min(room, vec2f(CORNER_REACH)), vec2f(1.0), room <= vec2f(1.000001));
}
// The shoulder A-B-C meets the middle quadratic C-D-C.yx tangentially
// at C on BD. Choose D so the midpoint is on the circle at 45 degrees.
// Now either half can shorten independently or become an exact arc.
struct Corner {
    a: vec2f,
    b: vec2f,
    c: vec2f,
    d: vec2f,
};
fn corner(r: f32, span: f32) -> Corner {
    let f = clamp((span - r) / ((CORNER_REACH - 1.0) * r), 0.0, 1.0);
    let b = vec2f(r * mix(0.733325, 0.7632, f), 0.0);
    let j = mix(0.498416, 0.4163, f);
    let d = vec2f((1.1715728753 * r - b.x * (1.0 - j)) / (2.0 + 2.0 * j));
    return Corner(vec2f(span, 0.0), b, mix(b, d, j), d);
}
// Area left of the quadratic, traversed down and left. The pixel
// starts with full rows, then a trapezoid under the clipped chord
// plus the signed area between chord and curve, cubic in the span.
fn quadCut(lo: vec2f, hi: vec2f, a: vec2f, b: vec2f, c: vec2f) -> f32 {
    let top = max(lo.y, a.y);
    let bottom = min(hi.y, c.y);
    if (bottom <= top || lo.x >= a.x) { return 0.0; }
    let width = hi.x - lo.x;
    if (hi.x <= c.x) { return width * (bottom - top); }
    let t0 = parameter(a.y, b.y, c.y, top);
    let t1 = parameter(a.y, b.y, c.y, bottom);
    let u = parameter(a.x, b.x, c.x, hi.x);
    let v = parameter(a.x, b.x, c.x, lo.x);
    if (t0 >= v) { return 0.0; }
    if (t1 <= u) { return width * (bottom - top); }
    let l = max(t0, u);
    let h = min(t1, v);
    let p = mix(mix(a, b, l), mix(b, c, l), l);
    let q = mix(mix(a, b, h), mix(b, c, h), h);
    let dt = h - l;
    let bow = (b.x-a.x)*(c.y-a.y) - (b.y-a.y)*(c.x-a.x);
    return width * (p.y-top) + ((p.x-lo.x)+(q.x-lo.x)) * 0.5 * (q.y-p.y)
         + bow * (dt*dt*dt / 3.0);
}
// The notch outside the curve consists of a square up to the
// diagonal point and two wings. Here x runs along one side.
fn wing(lo: vec2f, hi: vec2f, r: f32, span: f32, peak: f32) -> f32 {
    if (lo.x >= span || hi.x <= peak || lo.y >= peak) { return 0.0; }
    let a = vec2f(max(lo.x, peak), lo.y);
    let b = min(hi, vec2f(span, peak));
    if (span <= r) {
        return (b.x-a.x)*(b.y-a.y) - inside(vec2f(r)-b, vec2f(r)-a, r);
    }
    let q = corner(r, span);
    // Both chords lie outside the notch.
    if (a.y * (span-q.c.x) >= q.c.y * (span-a.x) && a.x+a.y >= q.c.x+q.c.y) { return 0.0; }
    return quadCut(a, b, q.a, q.b, q.c)
         + quadCut(a, b, q.c, (q.c + q.d) * 0.5, vec2f(peak));
}
// Edges relative to the pixel centre retain coverage at either end of a wide box.
// A signed distance for the smaller fragment program. Use the corner
// in this quadrant. Negative inside, in screen pixels.
fn distanceToBox(edges: vec4f, radii: vec4f) -> f32 {
    let center = (edges.xy + edges.zw) * 0.5;
    let halfSize = (edges.zw - edges.xy) * 0.5;
    let pair = select(radii.yz, radii.xw, center.x > 0.0);
    let radius = min(select(pair.y, pair.x, center.y > 0.0), min(halfSize.x, halfSize.y));
    let d = max(edges.xy, -edges.zw) + radius;
    return length(max(d, vec2f(0.0))) + min(0.0, max(d.x, d.y)) - radius;
}
fn cover(edges: vec4f, radii: vec4f) -> f32 {
    let size = edges.zw - edges.xy;
    let lo = max(vec2f(-0.5), edges.xy);
    let hi = min(vec2f(0.5), edges.zw);
    if (hi.x <= lo.x || hi.y <= lo.y) {
        return 0.0;
    }
    var area = (hi.x - lo.x) * (hi.y - lo.y);
    if (all(radii <= vec4f(0.0))) {
        return area;
    }
    if (COMPACT_COVERAGE) {
        return min(area, clamp(0.5 - distanceToBox(edges, radii), 0.0, 1.0));
    }
    let clipped = min(radii, vec4f(0.5 * min(size.x, size.y)));
    let largest = max(max(clipped.x, clipped.y), max(clipped.z, clipped.w));
    let gap = min(lo - edges.xy, edges.zw - hi);
    if (max(gap.x, gap.y) >= CORNER_REACH * largest) { return area; }
    for (var i = 0u; i < 4u; i++) {
        let r = clipped[i];
        if (r <= 0.0) { continue; }
        let s = vec2f(select(-1.0, 1.0, i == 1u || i == 2u), select(-1.0, 1.0, i >= 2u));
        let vertex = select(edges.xy, edges.zw, s > vec2f(0.0));
        let u = (vertex - lo) * s;
        let v = (vertex - hi) * s;
        let near = min(u, v);
        if (max(near.x, near.y) >= CORNER_REACH * r) { continue; }
        let far = max(u, v);
        let span = reach(size, clipped, i);
        let peak = r * 0.2928932188;
        let core = max(min(far, vec2f(peak)) - near, vec2f(0.0));
        area -= core.x * core.y + wing(near, far, r, span.x, peak)
                              + wing(near.yx, far.yx, r, span.y, peak);
    }
    return clamp(area, 0.0, 1.0);
}
fn erf(x: f32) -> f32 {
    let a = abs(x);
    let t = 1.0 / (1.0 + 0.3275911 * a);
    let y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
    return sign(x) * y;
}
// Height of the notch on the half past the diagonal, for shadow samples.
fn notchHeight(t: f32, q: Corner) -> f32 {
    let shoulder = t >= q.c.x;
    let a = select(q.c, q.a, shoulder);
    let b = select(q.d, q.b, shoulder);
    let c = select(q.c.yx, q.c, shoulder);
    // t is already in the decreasing x interval of this segment.
    let dx = a.x - t;
    let slope = a.x - b.x;
    let u = dx / (slope + sqrt(max(0.0, slope*slope - dx*(a.x - 2.0*b.x + c.x))));
    return evaluate(a.y, b.y, c.y, u);
}
// A clip also determines which client gets a tap. Keep the same
// shoulder as scene.store.inround even on the compact path. Evaluate
// the shallower half of the curve at the pixel centre instead of
// integrating the two wings. Unequal radii can cross the midpoint.
fn clipCover(edges: vec4f, radii: vec4f) -> f32 {
    if (!COMPACT_COVERAGE) { return cover(edges, radii); }
    let size = edges.zw - edges.xy;
    let clipped = min(radii, vec4f(0.5 * min(size.x, size.y)));
    let gap = min(-edges.xy, edges.zw);
    let radius = max(max(clipped.x, clipped.y), max(clipped.z, clipped.w));
    if (min(gap.x, gap.y) >= 0.5 && max(gap.x, gap.y) >= CORNER_REACH * radius) { return 1.0; }
    let extent = clamp(min(edges.zw, vec2f(0.5)) - max(edges.xy, vec2f(-0.5)), vec2f(0.0), vec2f(1.0));
    var area = extent.x * extent.y;
    for (var i = 0u; i < 4u; i++) {
        let r = clipped[i];
        let p = select(-edges.xy, edges.zw, vec2<bool>(i == 1u || i == 2u, i >= 2u));
        let t = max(p.x, p.y);
        if (r <= 0.0 || t >= CORNER_REACH * r) { continue; }
        let spans = reach(size, clipped, i);
        let span = select(spans.y, spans.x, p.x >= p.y);
        if (t >= span) { continue; }
        let x = max(t, r * 0.2928932188);
        var inset = r - sqrt(max(0.0, x * (2.0 * r - x)));
        if (span > r) { inset = notchHeight(x, corner(r, span)); }
        area = min(area, clamp(0.5 + min(p.x, p.y) - inset, 0.0, 1.0));
    }
    return area;
}
fn notch(a: f32, d: f32, r: f32, span: f32, s: f32, k: f32) -> f32 {
    let peak = r * 0.2928932188;
    if (a < -3.5 * s || a > peak + 3.5 * s) {
        return 0.0;
    }
    let t0 = max(d - 3.5 * s, 0.0);
    let t1 = min(d + 3.5 * s, span);
    if (t1 <= t0) {
        return 0.0;
    }
    let q = corner(r, span);
    var gl = array<vec2f, 5>(vec2f(-0.9061798459, 0.2369268851), vec2f(-0.5384693101, 0.4786286705), vec2f(0.0, 0.5688888889), vec2f(0.5384693101, 0.4786286705), vec2f(0.9061798459, 0.2369268851));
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
            var m = t;
            if (lo >= peak) {
                if (r >= span) { m = r - sqrt(max((2.0*r-t)*t, 0.0)); }
                else { m = notchHeight(t, q); }
            }
            let e = (t - d) * k;
            acc += gl[i].y * exp(-e * e) * (erf((m - a) * k) - base);
        }
        sum += acc * (hi - lo);
    }
    return sum * k * 0.1410473959;
}
fn blurred(edges: vec4f, radii: vec4f, sigma: f32) -> f32 {
    if (COMPACT_COVERAGE) {
        return 0.5 - 0.5 * erf(distanceToBox(edges, radii) * 0.7071067812 / max(sigma, 0.001));
    }
    let size = edges.zw - edges.xy;
    let s = sqrt(sigma * sigma + 0.0833333333);
    let k = 0.7071067812 / s;
    let limit = 0.5 * min(size.x, size.y);
    let r = min(radii, vec4f(limit));
    let left = -edges.x;
    let right = edges.z;
    let top = -edges.y;
    let bottom = edges.w;
    var v = 0.25 * (erf(left * k) + erf(right * k)) * (erf(top * k) + erf(bottom * k));
    for (var i = 0u; i < 4u; i++) {
        let radius = r[i];
        if (radius <= 0.0) { continue; }
        let p = vec2f(select(left, right, i == 1u || i == 2u), select(top, bottom, i >= 2u));
        if (max(p.x, p.y) > CORNER_REACH * radius + 3.5 * s || min(p.x, p.y) > 0.2928932188 * radius + 3.5 * s) {
            continue;
        }
        let span = reach(size, r, i);
        // For a broad blur, integrate the full notch with three weighted
        // samples matching its area, centroid and second moments. Positions
        // are in radii, weights in squared radii divided by pi.
        if (radius <= s && all(span >= vec2f(CORNER_REACH * radius))) {
            let t = radius * k;
            let x = p.x*k - t*vec3f(0.15050584, 0.63500136, 0.05775793);
            let y = p.y*k - t*vec3f(0.15050584, 0.05775793, 0.63500136);
            v -= t*t * dot(vec3f(0.041093424, 0.015401748, 0.015401748), exp(-(x*x+y*y)));
        } else {
            v -= notch(p.y, p.x, radius, span.x, s, k) + notch(p.x, p.y, radius, span.y, s, k);
        }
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
// At native resolution a pixel can cover exactly one whole texel.
// Keep fractional crops and edge pixels on the area filter.
fn sampleImage(q: Quad, at: vec2f, scale: f32) -> vec4f {
    let lo = at - .5;
    if all(q.source.zw == vec2f(scale)) && all(lo == floor(lo)) &&
       all(lo >= q.limit.xy) && all(at + .5 <= q.limit.zw) {
        let t = textureLoad(image, vec2i(lo), 0);
        return select(premultiply(t), t, (q.kind.x & FLAG_PREMULTIPLIED) != 0u);
    }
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
            sum += select(premultiply(t), t, (q.kind.x & FLAG_PREMULTIPLIED) != 0u) * (weight(ax, i) * y);
        }
    }
    if (wx * wy <= 0.0) { discard; }
    return sum / (wx * wy);
}
// Keep the compact entry points separate through the WGSL call graph.
// A box needs neither the image filter nor the outline crossing loops.
fn outlineColor(q: Quad, fill: vec4f) -> vec4f {
    let unit = (q.position.xy + screen.origin * screen.scale) / screen.scale;
    let step = 1.0 / (screen.scale * q.box.zw);
    let alpha = coverage(q.kind.z, (unit - q.box.xy) / q.box.zw, vec2f(step.x, 0.0), vec2f(0.0, step.y));
    return fill * alpha;
}
fn boxColor(q: Quad, fill: vec4f) -> vec4f {
    let scale = screen.scale;
    let pos = q.position.xy + screen.origin * scale;
    let edges = q.box - pos.xyxy;
    if (q.params.y > 0.0) {
        return fill * blurred(edges, q.radii * scale, q.params.y * scale);
    }
    return bordered(q, edges, fill);
}
fn imageColor(q: Quad) -> vec4f {
    let scale = screen.scale;
    let pos = q.position.xy + screen.origin * scale;
    let at = q.source.xy + ((pos - q.box.xy) / scale) * q.source.zw;
    var paint = sampleImage(q, at, scale);
    // Pictures made by this painter are already encoded.
    if ((q.kind.x & FLAG_ENCODED_BIT) == 0u) { paint = encoded(paint); }
    return bordered(q, q.box - pos.xyxy, paint);
}
fn bordered(q: Quad, edges: vec4f, paint: vec4f) -> vec4f {
    let scale = screen.scale;
    let cov = cover(edges, q.radii * scale);
    let width = q.params.x * scale;
    var v = paint * cov;
    if (width > 0.0) {
        let inner = min(cov, cover(edges + vec4f(width, width, -width, -width), max(q.radii * scale - vec4f(width), vec4f(0.0))));
        let edge = unpackInk(q.colors.zw);
        v = (edge + paint * (1.0 - edge.a)) * (cov - inner) + paint * inner;
    }
    return v;
}
fn clippedInk(q: Quad, color: vec4f) -> vec4f {
    let scale = screen.scale;
    let pos = q.position.xy + screen.origin * scale;
    var v = color;
    var inside = q.kind.y;
    for (var j = 0u; j < 2u && inside != 0u; j++) {
        let c = screen.rounds[(inside & 255u) - 1u];
        v *= clipCover(c.rect * scale - pos.xyxy, c.radii * scale);
        inside = inside >> 8u;
    }
    v *= 1.0 - q.params.z;
    if (v.a == 0.0) { discard; }
    if ((q.kind.x & FLAG_DIM) != 0u) {
        let grey = dot(linear(v).rgb, vec3f(0.22897456, 0.69173852, 0.07928691)) * 0.5;
        v = encoded(vec4f(vec3f(grey), v.a));
    }
    return v;
}
fn shaded(q: Quad, fill: vec4f) -> vec4f {
    let kind = q.kind.x & QUAD_KIND_BITS;
    var color: vec4f;
    if (kind == OutlineQuad) {
        color = outlineColor(q, fill);
    } else if (kind == ImageQuad) {
        color = imageColor(q);
    } else {
        color = boxColor(q, fill);
    }
    return clippedInk(q, color);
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
@fragment
fn imageBox(q: Quad) -> @location(0) vec4f {
    return clippedInk(q, imageColor(q));
}
@fragment
fn outlineInk(q: Quad) -> @location(0) vec4f {
    return clippedInk(q, outlineColor(q, ink(q)));
}
@fragment
fn solidBox(q: Quad) -> @location(0) vec4f {
    return clippedInk(q, boxColor(q, ink(q)));
}
// The blend patch is aligned to the destination's pixel grid. It
// preserves the encoded texels, with no filtering or color conversion.
@fragment
fn copyPatch(q: Quad) -> @location(0) vec4f {
    return textureLoad(image, vec2i(q.source.xy) + vec2i(q.position.xy), 0);
}
@fragment
fn fs(q: Quad) -> @location(0) vec4f {
    let fill = ink(q);
    // Plain fills need only the pixel's intersection with the rectangle.
    if (q.kind.x == 0u && q.kind.y == 0u && q.params.x <= 0.0 &&
        q.params.y <= 0.0 && all(q.radii <= vec4f(0.0))) {
        let edges = q.box - (q.position.xy + screen.origin * screen.scale).xyxy;
        let extent = max(min(edges.zw, vec2f(0.5)) - max(edges.xy, vec2f(-0.5)), vec2f(0.0));
        return fill * (extent.x * extent.y) * (1.0 - q.params.z);
    }
    return shaded(q, fill);
}
// The EDR drawable and the inspector consume premultiplied linear P3.
@fragment
fn present(q: Quad) -> @location(0) vec4f {
    let p = linear(textureLoad(image, vec2i(q.position.xy - q.source.xy), 0));
    // Round before the attachment store. Truncation there can lose the
    // smallest binary16 sample on the trip through the transfer curve.
    return vec4f(unpack2x16float(pack2x16float(p.xy)), unpack2x16float(pack2x16float(p.zw)));
}
