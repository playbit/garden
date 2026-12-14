// The painter has already resolved the glyphs into linear premultiplied P3.
// Present the same pixels over black, over white and as a linear alpha mask.
@group(0) @binding(0) var scene: texture_2d<f32>;
@group(0) @binding(1) var<storage, read_write> pixels: array<u32>;
fn srgb(c: vec3f) -> vec3f {
    return select(1.055*pow(max(c,vec3f(0.)),vec3f(1./2.4))-.055, c*12.92, c <= vec3f(.0031308));
}
@compute @workgroup_size(8,8)
fn main(@builtin(global_invocation_id) id: vec3u) {
    let size = textureDimensions(scene);
    let area = size.x*size.y;
    let off = id.y*size.x+id.x;
    let c = textureLoad(scene, id.xy, 0);
    let rgb = mat3x3f(vec3f(1.22494018, -0.04205695, -0.01963755),
                     vec3f(-0.22494018, 1.04205695, -0.07863605),
                     vec3f(0., 0., 1.09827360)) * c.rgb;
    pixels[off] = pack4x8unorm(vec4f(srgb(rgb).bgr,1.));
    pixels[off+area] = pack4x8unorm(vec4f(srgb(rgb+vec3f(1.-c.a)).bgr,1.));
    pixels[off+2u*area] = pack4x8unorm(vec4f(vec3f(c.a),1.));
}
