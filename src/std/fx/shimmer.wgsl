fn shimmer(q: Quad, x: f32) -> f32 {
    let turn = fract(x / q.source.y - q.source.x);
    let near = max(1.0 - 4.0 * min(turn, 1.0 - turn), 0.0);
    return q.source.z + (q.source.w - q.source.z) * near;
}
@fragment
fn fx(q: Quad) -> @location(0) vec4f {
    return shaded(q, ink(q) * shimmer(q, q.position.x / screen.scale + screen.origin.x));
}
