// std.outline.gpu.module supplies coverage() and reads "image" as its curve atlas.
@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var<storage, read> data: array<u32>;
@group(0) @binding(2) var<storage, read_write> pixels: array<u32>;

fn number(i: u32) -> f32 { return bitcast<f32>(data[i]); }
fn point2(i: u32) -> vec2f { return vec2f(number(i), number(i+1u)); }

fn linear(c: vec3f) -> vec3f {
    return select(pow((c+.055)/1.055, vec3f(2.4)), c/12.92, c <= vec3f(.04045));
}
fn srgb(c: vec3f) -> vec3f {
    return select(1.055*pow(max(c,vec3f(0.)),vec3f(1./2.4))-.055, c*12.92, c <= vec3f(.0031308));
}
fn ink(i: u32) -> vec4f {
    let c = unpack4x8unorm(data[i]);
    let a = c.a*number(i+1u);
    return vec4f(linear(c.rgb)*a, a);
}
fn brush(i: u32, p: vec2f) -> vec4f {
    if data[i] == 0u { return ink(i+1u); }
    let q = p.x*point2(i+2u) + p.y*point2(i+4u) + point2(i+6u);
    var t = dot(q, point2(i+8u)) + number(i+10u);
    if data[i] == 2u { t = distance(q,point2(i+8u))/number(i+10u); }
    let stops = i+11u;
    var prev = ink(stops+1u);
    if t < number(stops) { return prev; }
    for (var j=1u; j<data[i+1u]; j++) {
        let k = stops+3u*j;
        let next = ink(k+1u);
        if t < number(k) {
            return mix(prev, next, (t-number(k-3u))/(number(k)-number(k-3u)));
        }
        prev = next;
    }
    return prev;
}
fn mask(i: u32, p: vec2f, pixel: f32) -> f32 {
    if i == 0u { return 1.; }
    var a = 0.;
    for (var j=0u; j<data[i]; j++) {
        let k = i+1u+5u*j;
        let origin = point2(k+1u);
        let size = point2(k+3u);
        let at = p-origin;
        if all(at >= vec2f(-.5*pixel)) && all(at <= size+.5*pixel) {
            let footprint = pixel/size;
            a += coverage(data[k], at/size, vec2f(footprint.x,0.), vec2f(0.,footprint.y));
        }
    }
    return min(a,1.);
}
fn over(s: vec4f, b: vec4f) -> vec4f { return s + b*(1.-s.a); }
fn softlight(s: vec4f, b: vec4f) -> vec4f {
    if s.a == 0. || b.a == 0. { return over(s,b); }
    let x = s.rgb/s.a;
    let y = b.rgb/b.a;
    let d = select(sqrt(y), ((16.*y-12.)*y+4.)*y, y <= vec3f(.25));
    let blend = select(y+(2.*x-1.)*(d-y), y-(1.-2.*x)*y*(1.-y), x <= vec3f(.5));
    return vec4f(s.rgb*(1.-b.a)+b.rgb*(1.-s.a)+blend*s.a*b.a, s.a+b.a*(1.-s.a));
}
fn paint(root: u32, p: vec2f, pixel: f32) -> vec4f {
    let lo = point2(root+1u);
    let hi = point2(root+3u);
    let clip = clamp((min(p+.5*pixel,hi)-max(p-.5*pixel,lo))/pixel, vec2f(0.), vec2f(1.));
    if clip.x*clip.y == 0. { return vec4f(0.); }
    let tile = vec2u(clamp(floor(vec2f(p.x,950.-p.y)/80.),vec2f(0.),vec2f(15.)));
    let cell = data[root]+tile.x+16u*tile.y;
    var stack: array<vec4f, 8>;
    var depth = 0u;
    var c = vec4f(0.);
    for (var i=data[cell]; i<data[cell+1u]; i++) {
        let op = data[i];
        if op == 1u {
            stack[depth] = c;
            depth++;
            c = vec4f(0.);
        } else if op == 2u || op == 3u {
            depth -= 2u;
            let b = stack[depth+1u];
            if op == 2u { c *= b.a; } else { c = softlight(c,b); }
            c = over(c,stack[depth]);
        } else {
            let a = mask(data[op],p,pixel);
            if a > 0. { c = over(a*brush(data[op+1u],p),c); }
        }
    }
    return c*(clip.x*clip.y);
}
// Three columns, a 128 px em on top and a 24 px em below. Render a glyph
// once per size. Read back both backgrounds and alpha from that same result.
@compute @workgroup_size(8,8)
fn main(@builtin(global_invocation_id) id: vec3u) {
    if id.x >= 480u || id.y >= 180u { return; }
    let small = id.y >= 150u;
    let pixel = select(8.,1024./24.,small);
    let pos = vec2f(f32(id.x%160u)+.5, f32(id.y-select(0u,150u,small))+.5)*pixel;
    let c = paint(data[id.x/160u],vec2f(pos.x,950.-pos.y),pixel);
    let off = 3u*(id.y*480u+id.x);
    pixels[off] = pack4x8unorm(vec4f(srgb(c.rgb).bgr,1.));
    pixels[off+1u] = pack4x8unorm(vec4f(srgb(c.rgb+vec3f(1.-c.a)).bgr,1.));
    pixels[off+2u] = pack4x8unorm(vec4f(vec3f(c.a),1.));
}
