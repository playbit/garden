// std.outline.gpu.module supplies coverage() and reads "image" as its curve atlas.
@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var<storage, read> data: array<u32>;

fn number(i: u32) -> f32 { return bitcast<f32>(data[i]); }
fn point2(i: u32) -> vec2f { return vec2f(number(i), number(i+1u)); }

fn linear(c: vec3f) -> vec3f {
    return select(pow((c+.055)/1.055, vec3f(2.4)), c/12.92, c <= vec3f(.04045));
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
    var stops = i+11u;
    if data[i] == 2u {
        let v = q-point2(i+8u);
        let vd = dot(v,point2(i+10u));
        let k = number(i+12u);
        let root = sqrt(vd*vd + k*dot(v,v));
        t = (root-vd)/k;
        stops = i+13u;
    }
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
fn mask(i: u32, p: vec2f, pixel: vec2f) -> f32 {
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
fn sample_paint(root: u32, p: vec2f, pixel: f32) -> vec4f {
    let lo = point2(root+1u);
    let hi = point2(root+3u);
    var at = p;
    var footprint = vec2f(pixel);
    var area = 1.;
    if data[root+7u] != 0u {
        let a = max(p-.5*pixel,lo);
        let b = min(p+.5*pixel,hi);
        if any(a >= b) { return vec4f(0.); }
        at = .5*(a+b);
        footprint = b-a;
        area = (footprint.x/pixel)*(footprint.y/pixel);
    }
    var begin = data[root+5u];
    var end = data[root+6u];
    if pixel <= 1024./24. {
        let tile = vec2u(clamp(floor(8.*(at-lo)/(hi-lo)),vec2f(0.),vec2f(7.)));
        let cell = data[root]+tile.x+8u*tile.y;
        begin = data[cell];
        end = data[cell+1u];
    }
    var stack: array<vec4f, 8>;
    var depth = 0u;
    var c = vec4f(0.);
    for (var i=begin; i<end; i++) {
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
            let a = mask(data[op],at,footprint);
            if a > 0. { c = over(a*brush(data[op+1u],at),c); }
        }
    }
    return c*area;
}
// Integrate the completed color glyph before resolving a pixel. Adjacent
// or coincident antialiased masks may cover the same part of a pixel.
fn paint(root: u32, p: vec2f, pixel: f32) -> vec4f {
    let lo = point2(root+1u);
    let hi = point2(root+3u);
    if any(hi <= lo) || any(p+.5*pixel <= lo) || any(p-.5*pixel >= hi) { return vec4f(0.); }
    var sum = vec4f(0.);
    for (var y=0u; y<4u; y++) {
        for (var x=0u; x<4u; x++) {
            let offset = (vec2f(f32(x),f32(y))-1.5)*(.25*pixel);
            sum += sample_paint(root,p+offset,.25*pixel);
        }
    }
    return sum/16.;
}

struct Draw { clip: vec4f, origin: vec2f, pixel: f32, alpha: u32, screen: vec2f, dim: u32, tile: vec4u };
@group(1) @binding(0) var<uniform> u: Draw;
@group(1) @binding(1) var<storage,read_write> pixels: array<vec4f>;
@compute @workgroup_size(8,8) fn main(@builtin(global_invocation_id) id: vec3u) {
    if any(id.xy >= u.tile.zw) { return; }
    let p = vec2f(u.tile.xy+id.xy)+.5;
    let c = paint(data[0],(p-u.origin)*vec2f(u.pixel,-u.pixel),u.pixel)*unpack2x16float(u.alpha).x;
    let p3 = mat3x3f(vec3f(.8225929,.0331995,.0170853),vec3f(.177534,.9667835,.0723957),vec3f(0.,0.,.9103015))*c.rgb;
    let rgb = select(p3,vec3f(dot(p3,vec3f(.22897456,.69173852,.07928691))*.5),u.dim!=0u);
    pixels[id.x+id.y*u.tile.z] = vec4f(rgb,c.a);
}
