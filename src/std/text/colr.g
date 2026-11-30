-- Vector pages compiled from Noto Color Emoji. The compiler stores paint
-- records in font coordinates. The GPU evaluates them at the requested size.
type Atlas = rec texture wgpu.Texture, bytes int, pieces int

-- Disk layout: count, sorted original glyph IDs, paint and curve byte lengths,
-- followed by the two word arrays. The page compiler owns their contents.
type Page = rec count int, paints int, curves int

fn open bytes str -> opt Page = {
  if bytes.len < 16 || bytes.len % 4 != 0 then return None
  let n = int (load u32 bytes 0)
  let paints = 4 * (3 + n)
  if n < 1 || n > 64 || paints > bytes.len then return None
  let size = int (load u32 bytes (paints - 8))
  let curves = paints + size
  if size < n * 4 || size % 4 != 0 || curves > bytes.len then return None
  if int (load u32 bytes (paints - 4)) != bytes.len - curves then return None
  var previous = -1
  for i in 0..n {
    let id = int (load u32 bytes (4 + 4 * i))
    if id <= previous || id > 65535 then return None
    previous = id
  }
  Some Page { n, paints, curves }
}

fn slot bytes str, page Page, gid u32 -> opt int = {
  var lo = 0
  var hi = page.count
  while lo < hi {
    let mid = (lo + hi) / 2
    let id = load u32 bytes (4 + 4 * mid)
    if gid == id then return Some mid
    if gid < id then { hi = mid } else { lo = mid + 1 }
  }
  None
}

fn scalar bytes str, offset int -> f32 = load f32 bytes (4 * offset)

-- A page supplies closed quadratic pieces. Fill the atlas locations in
-- its paint records once before uploading them. The caller owns scratch.
fn atlas g ref wgpu.Gpu, dev wgpu.Device, q wgpu.Queue, curves str, paints view byte, words view byte -> Atlas = {
  var end = 0
  var i = 0
  var paths = 0
  while i < curves.len / 4 {
    let dst = 4 * int (load u32 curves (4 * i))
    let n = int (load u32 curves (4 * i + 4))
    i = i + 2
    assert n > 0 && n <= 256 && n * 6 <= curves.len / 4 - i
    assert dst >= 0 && dst <= paints.len - 20
    var path = outline.Path { }
    for _ in 0..n {
      let a = outline.Point { scalar curves i, scalar curves (i + 1) }
      let b = outline.Point { scalar curves (i + 2), scalar curves (i + 3) }
      let c = outline.Point { scalar curves (i + 4), scalar curves (i + 5) }
      push path.curves outline.Curve { a, b, c }
      i = i + 6
    }
    var p = try outline.prepare path words end
    store paints dst (u32 p.first)
    store paints (dst + 4) p.bounds.x
    store paints (dst + 8) p.bounds.y
    store paints (dst + 12) p.bounds.w
    store paints (dst + 16) p.bounds.h
    end = p.end
    paths = paths + 1
  }
  let rows = (end + 255) / 256
  assert rows > 0 && rows * 1024 <= words.len
  let extent = wgpu.Extent3D { 256, u32 rows, 1 }
  let tex = wgpu.device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g q wgpu.TexelCopyTextureInfo { texture = tex } words[0..rows * 1024] wgpu.TexelCopyBufferLayout { 0, 1024 } extent
  Atlas { tex, rows * 1024, paths }
}

fn module g ref wgpu.Gpu, dev wgpu.Device, stages str -> wgpu.ShaderModule = {
  var code = buffer byte
  for c in PAINT { push code c }
  for c in stages { push code c }
  outline.gpu.module g dev code[0..code.len]
}

const PAINT str = "// std.outline.gpu.module supplies coverage() and reads \"image\" as its curve atlas.\n@group(0) @binding(0) var image: texture_2d<f32>;\n@group(0) @binding(1) var<storage, read> data: array<u32>;\n\nfn number(i: u32) -> f32 { return bitcast<f32>(data[i]); }\nfn point2(i: u32) -> vec2f { return vec2f(number(i), number(i+1u)); }\n\nfn linear(c: vec3f) -> vec3f {\n    return select(pow((c+.055)/1.055, vec3f(2.4)), c/12.92, c <= vec3f(.04045));\n}\nfn srgb(c: vec3f) -> vec3f {\n    return select(1.055*pow(max(c,vec3f(0.)),vec3f(1./2.4))-.055, c*12.92, c <= vec3f(.0031308));\n}\nfn ink(i: u32) -> vec4f {\n    let c = unpack4x8unorm(data[i]);\n    let a = c.a*number(i+1u);\n    return vec4f(linear(c.rgb)*a, a);\n}\nfn brush(i: u32, p: vec2f) -> vec4f {\n    if data[i] == 0u { return ink(i+1u); }\n    let q = p.x*point2(i+2u) + p.y*point2(i+4u) + point2(i+6u);\n    var t = dot(q, point2(i+8u)) + number(i+10u);\n    var stops = i+11u;\n    if data[i] == 2u {\n        let v = q-point2(i+8u);\n        let vd = dot(v,point2(i+10u));\n        let k = number(i+12u);\n        let root = sqrt(vd*vd + k*dot(v,v));\n        t = (root-vd)/k;\n        stops = i+13u;\n    }\n    var prev = ink(stops+1u);\n    if t < number(stops) { return prev; }\n    for (var j=1u; j<data[i+1u]; j++) {\n        let k = stops+3u*j;\n        let next = ink(k+1u);\n        if t < number(k) {\n            return mix(prev, next, (t-number(k-3u))/(number(k)-number(k-3u)));\n        }\n        prev = next;\n    }\n    return prev;\n}\nfn mask(i: u32, p: vec2f, pixel: vec2f) -> f32 {\n    if i == 0u { return 1.; }\n    var a = 0.;\n    for (var j=0u; j<data[i]; j++) {\n        let k = i+1u+5u*j;\n        let origin = point2(k+1u);\n        let size = point2(k+3u);\n        let at = p-origin;\n        if all(at >= vec2f(-.5*pixel)) && all(at <= size+.5*pixel) {\n            let footprint = pixel/size;\n            a += coverage(data[k], at/size, vec2f(footprint.x,0.), vec2f(0.,footprint.y));\n        }\n    }\n    return min(a,1.);\n}\nfn over(s: vec4f, b: vec4f) -> vec4f { return s + b*(1.-s.a); }\nfn softlight(s: vec4f, b: vec4f) -> vec4f {\n    if s.a == 0. || b.a == 0. { return over(s,b); }\n    let x = s.rgb/s.a;\n    let y = b.rgb/b.a;\n    let d = select(sqrt(y), ((16.*y-12.)*y+4.)*y, y <= vec3f(.25));\n    let blend = select(y+(2.*x-1.)*(d-y), y-(1.-2.*x)*y*(1.-y), x <= vec3f(.5));\n    return vec4f(s.rgb*(1.-b.a)+b.rgb*(1.-s.a)+blend*s.a*b.a, s.a+b.a*(1.-s.a));\n}\nfn sample_paint(root: u32, p: vec2f, pixel: f32) -> vec4f {\n    let lo = point2(root+1u);\n    let hi = point2(root+3u);\n    var at = p;\n    var footprint = vec2f(pixel);\n    var area = 1.;\n    if data[root+7u] != 0u {\n        let a = max(p-.5*pixel,lo);\n        let b = min(p+.5*pixel,hi);\n        if any(a >= b) { return vec4f(0.); }\n        at = .5*(a+b);\n        footprint = b-a;\n        area = (footprint.x/pixel)*(footprint.y/pixel);\n    }\n    var begin = data[root+5u];\n    var end = data[root+6u];\n    if pixel <= 1024./24. {\n        let tile = vec2u(clamp(floor(8.*(at-lo)/(hi-lo)),vec2f(0.),vec2f(7.)));\n        let cell = data[root]+tile.x+8u*tile.y;\n        begin = data[cell];\n        end = data[cell+1u];\n    }\n    var stack: array<vec4f, 8>;\n    var depth = 0u;\n    var c = vec4f(0.);\n    for (var i=begin; i<end; i++) {\n        let op = data[i];\n        if op == 1u {\n            stack[depth] = c;\n            depth++;\n            c = vec4f(0.);\n        } else if op == 2u || op == 3u {\n            depth -= 2u;\n            let b = stack[depth+1u];\n            if op == 2u { c *= b.a; } else { c = softlight(c,b); }\n            c = over(c,stack[depth]);\n        } else {\n            let a = mask(data[op],at,footprint);\n            if a > 0. { c = over(a*brush(data[op+1u],at),c); }\n        }\n    }\n    return c*area;\n}\n// Integrate the completed color glyph before resolving a pixel. Adjacent\n// or coincident antialiased masks may cover the same part of a pixel.\nfn paint(root: u32, p: vec2f, pixel: f32) -> vec4f {\n    let lo = point2(root+1u);\n    let hi = point2(root+3u);\n    if any(hi <= lo) || any(p+.5*pixel <= lo) || any(p-.5*pixel >= hi) { return vec4f(0.); }\n    var sum = vec4f(0.);\n    for (var y=0u; y<4u; y++) {\n        for (var x=0u; x<4u; x++) {\n            let offset = (vec2f(f32(x),f32(y))-1.5)*(.25*pixel);\n            sum += sample_paint(root,p+offset,.25*pixel);\n        }\n    }\n    return sum/16.;\n}\n"
