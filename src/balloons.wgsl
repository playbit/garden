// One sky, three strings, three meshes and twelve pieces of confetti per pop.
// The shared texture takes premultiplied linear Display P3.
struct Sky {
    size: vec2f,
    time: f32,
    pad: f32,
    letters: array<vec4f, 3>,
    poses: array<vec4f, 3>,
    knots: array<vec4f, 3>,
}
@group(0) @binding(0) var<uniform> sky: Sky;
struct Quad {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    // Both values are constant across a quad. GLES can use either vertex.
    @location(1) @interpolate(flat, either) id: u32,
    @location(2) @interpolate(flat, either) tint: vec4f,
}
fn color(i: u32) -> vec3f {
    switch i % 3u {
        case 0u: { return vec3f(.91, .008, .047); }
        case 1u: { return vec3f(1., .395, .009); }
        default: { return vec3f(.115, .064, .85); }
    }
}
fn rotate(p: vec3f, a: vec4f) -> vec3f {
    let x = p.x * a.y + p.z * a.x;
    return vec3f(x * a.w - p.y * a.z, x * a.z + p.y * a.w, p.z * a.y - p.x * a.x);
}
struct Surface {
    @builtin(position) pos: vec4f,
    @location(0) normal: vec3f,
    @location(1) foil: vec3f,
    @location(2) @interpolate(flat, either) dye: vec3f,
}
@vertex fn inflate(@location(0) point: vec4f, @location(1) facing: vec4f,
                   @builtin(instance_index) lane: u32) -> Surface {
    let b = sky.letters[lane];
    let p = rotate(point.xyz, sky.poses[lane]);
    let xy = (b.xy + b.z*p.xy) / sky.size;
    let pos = vec4f(xy * vec2f(2.,-2.) + vec2f(-1.,1.), .5 - p.z*.42, 1.);
    return Surface(pos, rotate(facing.xyz, sky.poses[lane]), vec3f(facing.w, facing.z, point.x + point.y), color(lane));
}
@fragment fn silver(q: Surface) -> @location(0) vec4f {
    // Wrinkles run inwards from the welded edge and disturb the
    // reflected sky, horizon and long studio lights on the foil.
    let seam = abs(q.foil.y);
    let edge = 1. - smoothstep(.03, .94, seam);
    let u = q.foil.x + .12*q.foil.z;
    let folds = sin(vec2f(45., 72.)*u + vec2f(3., -5.)*seam);
    let dent = sin(vec2f(16.,23.)*u + vec2f(7.,4.)*seam);
    let normal = normalize(q.normal + vec3f((.011+.072*edge)*folds + .040*dent, 0.));
    let r = reflect(vec3f(0.,0.,-1.), normal);
    let horizon = smoothstep(-.22,.06,r.y) - smoothstep(.06,.46,r.y);
    let rim = 1. - max(0., normal.z);
    let light = .79 - .27*r.y - .47*horizon + .13*r.x;
    let stripe = 1. - smoothstep(.018, .24, abs(r.y+.64+.17*r.x));
    let window = smoothstep(.32,.84,r.z) * (1.-smoothstep(.03,.21,abs(r.x+.41)));
    let bright = stripe * smoothstep(-.74,.38,r.z) + .71*window;
    let crease = 1. - smoothstep(.0,.10,seam);
    var c = q.dye * (light + .43*bright + .33*rim);
    c += vec3f(.98, .99, 1.) * (bright*bright*.66 + .075*bright + .28*rim*rim*rim + .35*crease);
    return vec4f(c, 1.);
}
@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) id: u32) -> Quad {
    let uv = vec2f(select(0., 1., v == 1u || v == 4u || v == 5u),
                   select(0., 1., v == 2u || v == 3u || v == 5u));
    var p = uv;
    var xy = uv * sky.size;
    var tint = vec4f(1.);
    if id > 0u {
        let lane = (id - 1u) % 3u;
        let b = sky.letters[lane];
        if id <= 3u {
            let foot = rotate(vec3f(sky.knots[lane].xy, 0.), sky.poses[lane]);
            p = vec2f((uv.x - .5)*.4, uv.y*1.62);
            xy = b.xy + b.z * (p + foot.xy);
            tint = vec4f(color(lane), 1. / b.z);
            if b.w > 0. { xy = vec2f(0.); }
        } else {
            let i = (id - 4u) / 3u;
            let t = b.w;
            let a = f32(i)*.523599 + f32(lane)*.73;
            let dir = vec2f(cos(a), sin(a));
            let speed = 1.32 + .27*f32(i%3u);
            let offset = dir * (.34 + speed*t*(2.-t)) + vec2f(0., t*t*.96);
            let spin = a + t*7.;
            let u = vec2f(cos(spin), sin(spin));
            p = uv*2.-1.;
            let piece = (u*p.x + vec2f(-u.y,u.x)*p.y*.46)*.116;
            xy = b.xy + b.z*(offset + piece*(1.-t*t));
            tint = vec4f(select(color(i + lane), vec3f(.04,.76,.52), i%4u == 0u), 1.-t*t);
            if t == 0. { xy = vec2f(0.); }
        }
    }
    return Quad(vec4f(xy / sky.size * vec2f(2.,-2.) + vec2f(-1.,1.), 0.9, 1.), p, id, tint);
}
fn skyColor(uv: vec2f) -> vec3f {
    var c = mix(vec3f(.112,.486,.99), vec3f(.624,.938,1.), uv.y);
    // Two scalloped banks, with the distant one drifting more slowly.
    if uv.y > .62 {
        let x = uv.x*sky.size.x/sky.size.y;
        let far = vec2f(fract(x*1.7+sky.time/60.)-.5, (uv.y-.98)*1.7);
        let near = vec2f(fract(x*1.3+sky.time/30.+.4)-.5, (uv.y-1.14)*1.3);
        let edge = 1.6 / sky.size.y;
        let d = min(length(far)-.48,length(vec2f(abs(far.x)-.43, far.y-.042))-.366);
        let e = min(length(near)-.425,length(vec2f(abs(near.x)-.39, near.y-.06))-.387);
        c = mix(c,vec3f(.82,.966,1.), 1.-smoothstep(-edge,edge,d));
        c = mix(c,vec3f(1.,.996,.95), 1.-smoothstep(-edge,edge,e));
    }
    return c;
}
@fragment fn fs(q: Quad) -> @location(0) vec4f {
    let p = q.p;
    if q.id == 0u { return vec4f(skyColor(p),1.); }
    if q.id > 3u { return vec4f(q.tint.rgb,1.)*q.tint.a; }
    let aa = q.tint.a;
    let curve = .09*p.y*sin(p.y*4.2 + sky.time*1.5707963 + f32(q.id));
    let thread = max(abs(p.x-curve)-.011, p.y-1.55);
    let knot = max(abs(p.x)-.026-.47*p.y, p.y-.18);
    let mask = 1.-smoothstep(-aa,aa,min(thread,knot));
    let c = select(vec3f(.15,.27,.39), q.tint.rgb*(.73-1.7*p.x), p.y<.18);
    return vec4f(c,1.)*mask;
}
