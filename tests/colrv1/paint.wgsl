@group(0) @binding(2) var<storage, read_write> pixels: array<u32>;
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
