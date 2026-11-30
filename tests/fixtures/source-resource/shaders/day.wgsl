
@group(0) @binding(0) var<uniform> frame: vec4<u32>;
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32(i32(i & 1u) * 4 - 1), f32(i32(i >> 1u) * 4 - 1), 0.0, 1.0);
}
@fragment
fn fs(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    let t = f32(frame.x);
    let r = abs(fract((p.x + 4.0 * t) / 640.0) * 2.0 - 1.0);
    let g = abs(fract((p.y + 2.0 * t) / 400.0) * 2.0 - 1.0);
    let b = abs(fract(t / 240.0) * 2.0 - 1.0);
    return vec4<f32>(r, g, b, 1.0);
}
