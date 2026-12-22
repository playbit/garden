@group(0) @binding(0) var scene: texture_2d<f32>;
override clockwise: bool = false;
@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    return vec4f(f32(i32((i & 1u) * 4u) - 1), f32(i32((i >> 1u) * 4u) - 1), 0.0, 1.0);
}
@fragment
fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    var at = vec2i(p.xy);
    if (clockwise) {
        let pixel = vec2i(at.y, 719 - at.x);
        let size = vec2i(textureDimensions(scene, 0));
        at = ((pixel * 2 + vec2i(1)) * size) / vec2i(2560, 1440);
    }
    let p3 = textureLoad(scene, at, 0).rgb;
    let srgb = mat3x3f(vec3f(1.22494018, -0.04205695, -0.01963755),
                       vec3f(-0.22494018, 1.04205695, -0.07863605),
                       vec3f(0.0, 0.0, 1.09827360)) * p3;
    let c = clamp(srgb, vec3f(0.0), vec3f(1.0));
    let encoded = select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3f(0.0031308));
    return vec4f(encoded, 1.0);
}
