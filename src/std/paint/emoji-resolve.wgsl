struct Draw { clip: vec4f, origin: vec2f, pixel: f32, alpha: u32, screen: vec2f, dim: u32, tile: vec4u };
@group(0) @binding(0) var<uniform> u: Draw;
@group(0) @binding(1) var<storage,read> pixels: array<vec4f>;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let a = max(u.clip.xy,vec2f(u.tile.xy));
    let b = min(u.clip.zw,vec2f(u.tile.xy+u.tile.zw));
    let p = vec2f(select(a.x,b.x,i==1u||i==4u||i==5u),select(a.y,b.y,i==2u||i==3u||i==5u));
    return vec4f((p/u.screen*2.-1.)*vec2f(1.,-1.),0.,1.);
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    let xy = vec2u(p.xy)-u.tile.xy;
    // Glyph rasterization and the gamut matrix are linear. Convert the
    // completed glyph to encoded Display P3 before source-over.
    let c = pixels[xy.x+xy.y*u.tile.z];
    if (c.a == 0.) { return vec4f(0); }
    let x = c.rgb / c.a;
    let rgb = select(1.055 * pow(max(x, vec3f(0)), vec3f(1./2.4)) - .055, 12.92*x, x <= vec3f(.0031308));
    return vec4f(rgb*c.a, c.a);
}
