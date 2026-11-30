@group(0) @binding(2) var<storage, read_write> pixels: array<u32>;
// The page's root table is in original glyph-ID order. Draw up to sixteen
// columns at UI size or six enlarged glyphs at a time, with space for overshoot.
@group(0) @binding(3) var<uniform> sheet: vec4u; // first, count, em, columns
@compute @workgroup_size(8,8)
fn main(@builtin(global_invocation_id) id: vec3u) {
    let tile = vec2u(sheet.z*25u/16u, sheet.z*3u/2u);
    let width = tile.x*sheet.w;
    let rows = (sheet.y+sheet.w-1u)/sheet.w;
    if id.x >= width || id.y >= tile.y*rows { return; }
    let pos = id.xy/tile;
    let index = pos.x + pos.y*sheet.w;
    var c = vec4f(0.);
    if index < sheet.y {
        let pixel = 1024./f32(sheet.z);
        let xy = (vec2f(id.xy%tile)+.5)*pixel;
        c = paint(data[sheet.x+index],vec2f(xy.x-192.,1088.-xy.y),pixel);
    }
    let off = (id.y*width + id.x)*3u;
    pixels[off] = pack4x8unorm(vec4f(srgb(c.rgb).bgr,1.));
    pixels[off+1u] = pack4x8unorm(vec4f(srgb(c.rgb+vec3f(1.-c.a)).bgr,1.));
    pixels[off+2u] = pack4x8unorm(vec4f(vec3f(c.a),1.));
}
