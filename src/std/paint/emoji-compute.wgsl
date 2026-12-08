struct Draw { clip: vec4f, origin: vec2f, pixel: f32, alpha: u32, screen: vec2f, slot: u32, dim: u32, tile: vec4u };
@group(1) @binding(0) var<uniform> u: Draw;
@group(1) @binding(1) var<storage,read_write> pixels: array<vec4f>;
@compute @workgroup_size(8,8) fn main(@builtin(global_invocation_id) id: vec3u) {
    if any(id.xy >= u.tile.zw) { return; }
    let p = vec2f(u.tile.xy+id.xy)+.5;
    let c = paint(data[u.slot],(p-u.origin)*vec2f(u.pixel,-u.pixel),u.pixel)*unpack2x16float(u.alpha).x;
    let p3 = mat3x3f(vec3f(.8225929,.0331995,.0170853),vec3f(.177534,.9667835,.0723957),vec3f(0.,0.,.9103015))*c.rgb;
    let rgb = select(p3,vec3f(dot(p3,vec3f(.22897456,.69173852,.07928691))*.5),u.dim!=0u);
    pixels[id.x+id.y*u.tile.z] = vec4f(rgb,c.a);
}
