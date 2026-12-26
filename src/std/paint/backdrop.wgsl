@fragment
fn blur(q: Quad) -> @location(0) vec4f {
    let at = vec2i(q.position.xy);
    let along = vec2i(q.source.xy);
    let lo = vec2i(q.limit.xy);
    let hi = vec2i(q.limit.zw) - vec2i(1);
    let k = 0.7071067812 / q.source.z;
    let reach = i32(q.source.w);
    var sum = vec4f(0.0);
    var total = 0.0;
    var below = erf((-f32(reach) - 0.5) * k);
    for (var i = -reach; i <= reach; i++) {
        let above = erf((f32(i) + 0.5) * k);
        sum += textureLoad(image, clamp(at + along * i, lo, hi), 0) * (above - below);
        total += above - below;
        below = above;
    }
    return clippedInk(q, boxColor(q, sum / total));
}
fn beneath(q: Quad) -> vec4f {
    let c = (q.position.xy - q.source.xy) * q.source.z - vec2f(0.5);
    let f = fract(c);
    let a = vec2i(floor(c));
    let lo = vec2i(q.limit.xy);
    let hi = vec2i(q.limit.zw) - vec2i(1);
    let t00 = textureLoad(image, clamp(a, lo, hi), 0);
    let t10 = textureLoad(image, clamp(a + vec2i(1, 0), lo, hi), 0);
    let t01 = textureLoad(image, clamp(a + vec2i(0, 1), lo, hi), 0);
    let t11 = textureLoad(image, clamp(a + vec2i(1, 1), lo, hi), 0);
    return mix(mix(t00, t10, f.x), mix(t01, t11, f.x), f.y);
}
@fragment
fn backdrop(q: Quad) -> @location(0) vec4f {
    let tint = ink(q);
    let paint = tint + vec4f(beneath(q).rgb, 1.0) * (1.0 - tint.a);
    return clippedInk(q, boxColor(q, paint));
}
