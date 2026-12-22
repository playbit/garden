fn word(i: u32) -> u32 {
    return pack4x8unorm(textureLoad(image, vec2u(i % 256u, i / 256u), 0));
}
fn point(i: u32, vertical: bool) -> vec2f {
    let n = word(i);
    let p = vec2f(f32(n & 65535u), f32(n >> 16u)) / 65535.;
    return select(p, p.yx, vertical);
}
// Invert the monotone y coordinate. The rationalized root also works
// for lines; clamp the ends to include a vertex at the limit of a strip.
fn parameter(a: f32, b: f32, c: f32, y: f32) -> f32 {
    let up = c > a;
    if y <= min(a,c) { return select(1., 0., up); }
    if y >= max(a,c) { return select(0., 1., up); }
    let origin = a-y;
    let slope = b-a;
    let root = sqrt(max(0., slope*slope - origin*(a-2.*b+c)));
    return clamp(-origin/(slope + select(-root,root,up)), 0., 1.);
}
fn evaluate(a: f32, b: f32, c: f32, t: f32) -> f32 {
    return mix(mix(a,b,t),mix(b,c,t),t);
}
// At zero radius return the ray crossing. Inside a strip with stable
// crossing order, return its mean x with respect to y. The two Gauss
// nodes in t integrate the cubic x(t)*y'(t) exactly. Their derivative
// weights sum to the strip height up to the common change of variable.
fn crossing(off: u32, p: vec2f, vertical: bool, pixels: f32, radius: f32) -> vec2f {
    let a = point(off, vertical) - p;
    let c = point(off + 2u, vertical) - p;
    if (a.y > 0.) == (c.y > 0.) { return vec2f(0.); }
    let sign = select(-1., 1., c.y > a.y);
    if min(a.x, c.x)*pixels >= .5 { return vec2f(.5, sign); }
    if max(a.x, c.x)*pixels <= -.5 { return vec2f(-.5, sign); }
    if a.x == c.x { return vec2f(a.x*pixels, sign); }
    let b = point(off + 1u, vertical) - p;
    let ab = b - a;
    let bc = c - b;
    if radius == 0. || ab.x*bc.y == ab.y*bc.x {
        let t = parameter(a.y,b.y,c.y,0.);
        return vec2f(evaluate(a.x,b.x,c.x,t)*pixels, sign);
    }
    let t0 = parameter(a.y,b.y,c.y,-radius);
    let t1 = parameter(a.y,b.y,c.y,radius);
    let mid = .5*(t0+t1);
    let step = .2886751346*(t1-t0);
    let l = mid-step;
    let r = mid+step;
    let wl = mix(ab.y,bc.y,l);
    let wr = mix(ab.y,bc.y,r);
    if wl+wr == 0. { return vec2f(evaluate(a.x,b.x,c.x,mid)*pixels, sign); }
    let mean = mix(evaluate(a.x,b.x,c.x,l), evaluate(a.x,b.x,c.x,r), wr/(wl+wr));
    return vec2f(mean*pixels, sign);
}
// Integrate the length of intervals with nonzero winding in [-.5,.5].
// Outside crossings only initialize the integer winding. Most pixels
// have at most one distinct inside crossing and need one band scan.
// For narrow or overlapping strokes, visit further crossings in order.
fn ray(base: u32, p: vec2f, pixels: f32, radius: f32) -> f32 {
    let band = word(base + u32(clamp(p.y * 8., 0., 7.)));
    let count = band & 511u;
    var hi = .5;
    var winding = 0;
    var area = 0.;
    for (var scan = 0u; scan <= count; scan++) {
        var next = -.5;
        var change = 0;
        var more = false;
        for (var i = 0u; i < count; i++) {
            let index = word(base + (band >> 9u) + i);
            if index >= 0x80000000u { continue; }
            let e = crossing(base + index, p, false, pixels, radius);
            if e.y == 0. || e.x <= -.5 { continue; }
            if e.x >= hi {
                if scan == 0u { winding += i32(e.y); }
            } else if e.x > next {
                more = more || next > -.5;
                next = e.x;
                change = i32(e.y);
            } else if e.x == next {
                change += i32(e.y);
            } else { more = true; }
        }
        let filled = winding != 0;
        if filled { area += hi - next; }
        winding += change;
        if !more {
            if winding != 0 { area += next + .5; }
            break;
        }
        hi = next;
    }
    return area;
}
// Split the pixel along y at vertices and where a curve enters either
// side. A straight boundary has linear slice length between these events,
// regardless of the position or number of its collinear vertices.
struct Cuts { at: array<f32, 8>, n: u32, full: bool, after: f32, nearby: bool, winding: i32 }
fn insert_cut(cuts: ptr<function, Cuts>, y: f32) {
    if y <= (*cuts).after || y >= .5 { return; }
    var i = 0u;
    while i < (*cuts).n && (*cuts).at[i] < y { i++; }
    if i < (*cuts).n && (*cuts).at[i] == y { return; }
    if (*cuts).n == 8u {
        (*cuts).full = true;
        if i == 8u { return; }
    } else { (*cuts).n++; }
    for (var j = (*cuts).n - 1u; j > i; j--) { (*cuts).at[j] = (*cuts).at[j-1u]; }
    (*cuts).at[i] = y;
}
fn events(base: u32, uv: vec2f, span: vec2f, scale: vec2f, after: f32) -> Cuts {
    var cuts: Cuts;
    cuts.after = after;
    let lo = uv - .5*span;
    let hi = uv + .5*span;
    var sides = 0u;
    let center = u32(clamp(uv.y*8., 0., 7.));
    let low = u32(clamp(lo.y*8., 0., 7.));
    let high = u32(clamp(hi.y*8., 0., 7.));
    for (var row = low; row <= high; row++) {
        let band = word(base + row);
        for (var i = 0u; i < (band & 511u); i++) {
            let index = word(base + (band >> 9u) + i);
            if index >= 0x80000000u {
                let x = f32(index & 65535u)/65535.;
                let y = f32((row << 13u) | ((index >> 16u) & 8191u))/65535.;
                if x >= lo.x && x <= hi.x { insert_cut(&cuts, (y - uv.y)*scale.y); }
                continue;
            }
            let off = base + index;
            let a = point(off, false);
            let c = point(off + 2u, false);
            let lower = min(a, c);
            let upper = max(a, c);
            if lower.x > hi.x {
                if row == center && (a.y > uv.y) != (c.y > uv.y) {
                    cuts.winding += select(-1, 1, c.y > a.y);
                }
                continue;
            }
            if upper.x < lo.x || lower.y > hi.y || upper.y < lo.y { continue; }
            cuts.nearby = true;
            if lower.x <= lo.x { sides |= 1u; }
            if upper.x >= hi.x { sides |= 2u; }
            if a.x >= lo.x && a.x <= hi.x { insert_cut(&cuts, (a.y - uv.y)*scale.y); }
        }
    }
    for (var side = 0u; side < 2u; side++) {
        if (sides & (1u << side)) == 0u { continue; }
        let x = uv.x + (f32(side) - .5)*span.x;
        let band = word(base + 8u + u32(clamp(x*8., 0., 7.)));
        for (var i = 0u; i < (band & 511u); i++) {
            let off = base + word(base + (band >> 9u) + i);
            let e = crossing(off, vec2f(uv.y, x), true, scale.y, 0.);
            if e.y != 0. { insert_cut(&cuts, e.x); }
        }
    }
    return cuts;
}
fn coverage(base: u32, uv: vec2f, dx: vec2f, dy: vec2f) -> f32 {
    let span = max(abs(dx) + abs(dy), vec2f(0.00000001));
    // Four horizontal slices instead of the full event sweep on small GPUs.
    if (COMPACT_COVERAGE) {
        var sum = 0.;
        for (var i = 0u; i < 4u; i++) {
            let y = (f32(i) - 1.5) * .25 * span.y;
            sum += ray(base, uv + vec2f(0., y), 1. / span.x, .125 * span.y);
        }
        return .25 * sum;
    }
    let scale = 1. / span;
    var lower = -.5;
    var area = 0.;
    // Keep the next eight heights. Only crowded pixels repeat the band
    // search. Each curve supplies a start and at most two side crossings,
    // in addition to the outline's at most 255 interior crossing points.
    for (var page = 0u; page <= (3u*256u+255u)/8u; page++) {
        var cuts = events(base, uv, span, scale, lower);
        if !cuts.nearby { return select(0., 1., cuts.winding != 0); }
        let count = cuts.n + select(1u, 0u, cuts.full);
        for (var i = 0u; i < count; i++) {
            var upper = .5;
            if i < cuts.n { upper = cuts.at[i]; }
            let radius = .5*(upper - lower);
            let mid = .5*(upper + lower);
            area += (upper - lower)*ray(base, uv + vec2f(0., mid*span.y), scale.x, radius*span.y);
            lower = upper;
        }
        if !cuts.full { break; }
    }
    return clamp(area, 0., 1.);
}
