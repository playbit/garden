-- Ordered linear Display P3 drawing into a caller-owned texture view.

-- The pipeline's two stages. screen is the target's size in pixels and
-- how many halves of a pixel a unit of the scene is each way. An
-- instance is box, the quad on the target in units, x0, y0, x1, y1,
-- already clipped; source, where the node's first unit reads the
-- texture, x and y, and how far a unit of the node steps there, in
-- 16.16; origin, the node's corner in units; limit, the texel past the
-- node's source each way, which no pixel of it reads; and paint, the
-- two words of straight RGBA16Float color, then the kind (rect, image,
-- or glyph) and the DIM bit. DIM preserves alpha and halves P3 luminance.
-- axis says where a pixel's square lies along an axis, including the
-- texels it covers, at most 16, how much of it is outside the node, in
-- 128ths, and the square's length, 0 when it is longer than 16 texels and
-- each counts the same (weight).
const SHADER str = "@group(0) @binding(0) var<uniform> screen: vec4<u32>;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Quad {\n    @builtin(position) position: vec4<f32>,\n    @location(0) @interpolate(flat) source: vec4<u32>,\n    @location(1) @interpolate(flat) origin: vec2<i32>,\n    @location(2) @interpolate(flat) limit: vec2<u32>,\n    @location(3) @interpolate(flat) paint: vec4<u32>,\n};\n@vertex\nfn vs(@builtin(vertex_index) v: u32, @location(0) box: vec4<i32>, @location(1) source: vec4<u32>, @location(2) origin: vec2<u32>, @location(3) limit: vec2<u32>, @location(4) paint: vec4<u32>) -> Quad {\n    let x = f32(select(box.x, box.z, v == 1u || v == 4u || v == 5u) * i32(screen.z)) / 2.0;\n    let y = f32(select(box.y, box.w, v == 2u || v == 3u || v == 5u) * i32(screen.z)) / 2.0;\n    var q: Quad;\n    q.position = vec4<f32>(x / f32(screen.x) * 2.0 - 1.0, 1.0 - y / f32(screen.y) * 2.0, 0.0, 1.0);\n    q.source = source;\n    q.origin = bitcast<vec2<i32>>(origin);\n    q.limit = limit;\n    q.paint = paint;\n    return q;\n}\nfn at(d: u32, step: u32) -> u32 {\n    let h = screen.z;\n    return d / h * step + d % h * step / h;\n}\nstruct Axis {\n    first: u32,\n    n: u32,\n    a: u32,\n    b: u32,\n    span: u32,\n    out: u32,\n};\nfn axis(d0: i32, step: u32, end: u32) -> Axis {\n    var s: Axis;\n    let d1 = u32(d0 + 2);\n    var before = 0u;\n    if (d0 < 0) {\n        before = at(u32(-d0), step);\n    }\n    s.a = at(u32(max(d0, 0)), step);\n    var b = at(d1, step);\n    if (b <= s.a) {\n        b = s.a + 1u;\n    }\n    s.b = min(b, end);\n    s.span = before + b - s.a;\n    s.out = (before + b - s.b) * 128u / s.span;\n    s.first = s.a >> 16u;\n    s.n = 0u;\n    if (s.b > s.a) {\n        s.n = ((s.b - 1u) >> 16u) - s.first + 1u;\n    }\n    if (s.n > 16u) {\n        s.n = 16u;\n        s.span = 0u;\n        s.out = 0u;\n    }\n    return s;\n}\nfn weight(s: Axis, i: u32) -> u32 {\n    if (s.span == 0u) {\n        return 1u;\n    }\n    let t = (s.first + i) << 16u;\n    return (min(s.b, t + 65536u) - max(s.a, t)) * 128u / s.span;\n}\nfn premultiply(c: vec4f) -> vec4f {\n    return vec4f(c.rgb * c.a, c.a);\n}\n@fragment\nfn fs(q: Quad) -> @location(0) vec4<f32> {\n    let kind = q.paint.z & 3u;\n    let color = premultiply(vec4f(unpack2x16float(q.paint.x), unpack2x16float(q.paint.y)));\n    var v = color;\n    if (kind == 3u) {\n        let step = 2. / (f32(screen.z) * bitcast<vec2f>(q.limit));\n        let uv = (bitcast<vec2f>(q.source.xy) + (q.position.xy * (2. / f32(screen.z)) - vec2f(q.origin))) / bitcast<vec2f>(q.limit);\n        v = color * coverage(0u, uv, vec2f(step.x,0.), vec2f(0.,step.y));\n    } else if (kind != 0u) {\n        let d = vec2<i32>(q.position.xy) * 2 - q.origin * i32(screen.z);\n        let ax = axis(d.x, q.source.z, (q.limit.x - q.source.x) << 16u);\n        let ay = axis(d.y, q.source.w, (q.limit.y - q.source.y) << 16u);\n        var sum = vec4f(0.0);\n        var wx = ax.out;\n        for (var i = 0u; i < ax.n; i++) {\n            wx += weight(ax, i);\n        }\n        var wy = ay.out;\n        for (var j = 0u; j < ay.n; j++) {\n            let y = weight(ay, j);\n            wy += y;\n            for (var i = 0u; i < ax.n; i++) {\n                let texel = textureLoad(image, q.source.xy + vec2<u32>(ax.first + i, ay.first + j), 0);\n                sum += premultiply(texel) * f32(weight(ax, i) * y);\n            }\n        }\n        let total = wx * wy;\n        if (total == 0u) { discard; }\n        v = sum / f32(total);\n        if (kind == 2u) { v = color * v.a; }\n    }\n    if (v.a == 0.0) { discard; }\n    if ((q.paint.z & 4u) != 0u) {\n        let grey = dot(v.rgb, vec3f(0.22897456, 0.69173852, 0.07928691)) * 0.5;\n        v = vec4f(vec3f(grey), v.a);\n    }\n    return v;\n}\n"

-- An instance as the vertex buffer holds it.
type Instance = rec
  x0 i32,
  y0 i32,
  x1 i32,
  y1 i32,
  srcx u32,
  srcy u32,
  stepx u32,
  stepy u32,
  originx i32,
  originy i32,
  limitx u32,
  limity u32,
  color u64,
  kind u32,
  pad u32

type QuadKind = enum u32 SolidQuad#0 | ImageQuad#1 | GlyphQuad#2 | OutlineQuad#3

const FLAG_DIM u32 = 4

-- An instance's bytes, and how many the buffer holds: 393,216 bytes,
-- one write command of the wire. Were every instance of a part to read
-- another texture than the one before it, the part's draws would be
-- 6,144 pairs of commands of 32 bytes, under half of what the library's
-- batch holds (std.wgpu.room).
const INSTANCE int = 64

const INSTANCES int = 6144
const STAGED int = 393216

-- The shader's uniform: the target's size in pixels, and a unit's
-- halves of a pixel each way.
type Screen = rec
  w u32,
  h u32,
  halves u32,
  pad u32

-- The caller submits one batch before refilling its instance buffer. Each
-- subsequent pass loads the same target, preserving ordering across chunks.
type Batch = rec
  staged arr 393216 byte,
  groups arr 6144 wgpu.BindGroup,
  count int,
  cleared bool

type Renderer = rec
  device wgpu.Device,
  queue wgpu.Queue,
  pipeline wgpu.RenderPipeline,
  layout wgpu.BindGroupLayout,
  screen wgpu.Buffer,
  instances wgpu.Buffer,
  written Screen

type Texture = rec texture wgpu.Texture, view wgpu.TextureView, group wgpu.BindGroup

fn start g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, format u32 -> Renderer = {
  let module = outline.gpu.module g device SHADER
  var buffers = arr 1 wgpu.VertexBufferLayout
  buffers[0] = wgpu.VertexBufferLayout { u64 INSTANCE, wgpu.STEP_INSTANCE, 5 }
  var attributes = arr 5 wgpu.VertexAttribute
  attributes[0] = wgpu.VertexAttribute { wgpu.VERTEX_SINT32X4, 0, 0 }
  attributes[1] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X4, 16, 1 }
  attributes[2] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X2, 32, 2 }
  attributes[3] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X2, 40, 3 }
  attributes[4] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X4, 48, 4 }
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 wgpu.ColorTargetState
  targets[0] = wgpu.ColorTargetState { format, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  let pipeline = wgpu.device.createrenderpipeline g device wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..1] attributes[0..5] "fs" targets[0..1]
  let screen = wgpu.device.createbuffer g device wgpu.BufferDescriptor { 16, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  wgpu.shadermodule.release g module
  Renderer { device = device, queue = queue, pipeline = pipeline, layout = wgpu.renderpipeline.getbindgrouplayout g pipeline 0, screen = screen, instances = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 STAGED, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST } }
}

fn begin g ref wgpu.Gpu, renderer ref Renderer, batch ref Batch, s Screen = {
  batch.count = 0
  batch.cleared = false
  if s.w != renderer.written.w || s.h != renderer.written.h || s.halves != renderer.written.halves then {
    wgpu.queue.writebuffer g renderer.queue renderer.screen 0 (encode s)
    renderer.written = s
  }
}

fn picture g ref wgpu.Gpu, renderer ref Renderer, w u32, h u32, format u32, bytes view byte -> Texture = {
  let size = wgpu.Extent3D { w, h, 1 }
  let hdr = format == wgpu.FORMAT_RGBA16FLOAT
  let texture = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { size, format, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST }
  wgpu.queue.writetexture g renderer.queue wgpu.TexelCopyTextureInfo { texture = texture } bytes wgpu.TexelCopyBufferLayout { 0, w * (if hdr then 8 else 4) } size
  let view = wgpu.texture.createview g texture
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = renderer.screen, size = 16 }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = view }
  Texture { texture = texture, view = view, group = wgpu.device.createbindgroup g renderer.device renderer.layout entries[0..2] }
}

type Clip = rec
  x0 int,
  y0 int,
  x1 int,
  y1 int

fn clipto k Clip, x int, y int, w int, h int -> Clip = Clip { (if k.x0 > x then k.x0 else x), (if k.y0 > y then k.y0 else y), (if k.x1 < x + w then k.x1 else x + w), (if k.y1 < y + h then k.y1 else y + h) }

fn wrap v int -> i32 = {
  var r = v % 4294967296
  if r < 0 then r = r + 4294967296
  if r >= 2147483648 then r = r - 4294967296
  i32 r
}

fn rect batch ref Batch, k Clip, x int, y int, w int, h int, color u64, dim u32 = {
  let b = clipto k x y w h
  if b.x0 < b.x1 && b.y0 < b.y1 && color >> 48 != 0 then quad batch b Instance { color = color, kind = u32 SolidQuad | dim } wgpu.BindGroup { }
}

fn image batch ref Batch, k Clip, x int, y int, w int, h int, source Clip, group wgpu.BindGroup, dim u32 = {
  let b = clipto k x y w h
  if b.x0 >= b.x1 || b.y0 >= b.y1 then return
  quad batch b Instance { srcx = u32 source.x0, srcy = u32 source.y0, stepx = u32 ((source.x1 - source.x0) * 65536 / w), stepy = u32 ((source.y1 - source.y0) * 65536 / h), originx = wrap x, originy = wrap y, limitx = u32 source.x1, limity = u32 source.y1, kind = u32 ImageQuad | dim } group
}

fn glyph batch ref Batch, k Clip, x int, baseline int, face text.Face, placed text.Glyph, color u64, group wgpu.BindGroup, dim u32 = {
  let gx = x + placed.x
  let gy = baseline + placed.y
  let b = clipto k gx gy face.cellw face.cellh
  if b.x0 < b.x1 && b.y0 < b.y1 then quad batch b Instance { srcx = placed.id * u32 face.cellw, stepx = 65536, stepy = 65536, originx = wrap gx, originy = wrap gy, limitx = (placed.id + 1) * u32 face.cellw, limity = u32 face.cellh, color = color, kind = u32 GlyphQuad | dim } group
}

fn contour batch ref Batch, k Clip, x int, y int, w int, h int, ink u64, group wgpu.BindGroup, dim u32 = {
  placedcontour batch k x y outline.Bounds { 0, 0, f32 w, f32 h } ink group dim
}

-- Keep the integral scene translation separate from the fractional local
-- box; feed the shader the distance from the (clipped) quad to its origin.
fn placedcontour batch ref Batch, k Clip, x int, y int, box outline.Bounds, ink u64, group wgpu.BindGroup, dim u32 = {
  let lo = x + trunc (float box.x) - 1
  let top = y + trunc (float box.y) - 1
  let b = clipto k lo top (x + trunc (float (box.x + box.w)) + 2 - lo) (y + trunc (float (box.y + box.h)) + 2 - top)
  if b.x0 >= b.x1 || b.y0 >= b.y1 || box.w <= 0 || box.h <= 0 then return
  let sx = f32 (b.x0 - x) - box.x
  let sy = f32 (b.y0 - y) - box.y
  quad batch b Instance { srcx = try decode u32 (encode sx), srcy = try decode u32 (encode sy), originx = i32 b.x0, originy = i32 b.y0, limitx = try decode u32 (encode box.w), limity = try decode u32 (encode box.h), color = ink, kind = u32 OutlineQuad | dim } group
}

fn quad batch ref Batch, b Clip, q Instance, group wgpu.BindGroup = {
  var v = q
  v.x0 = i32 b.x0
  v.y0 = i32 b.y0
  v.x1 = i32 b.x1
  v.y1 = i32 b.y1
  store batch.staged[0..STAGED] (batch.count * INSTANCE) v
  batch.groups[batch.count] = group
  batch.count = batch.count + 1
}

fn part g ref wgpu.Gpu, renderer ref Renderer, batch ref Batch, fallback wgpu.BindGroup, view wgpu.TextureView = {
  use wgpu.renderpass
  if batch.count != 0 then wgpu.queue.writebuffer g renderer.queue renderer.instances 0 batch.staged[0..batch.count * INSTANCE]
  let encoder = wgpu.device.createcommandencoder g renderer.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, (if batch.cleared then wgpu.LOAD_LOAD else wgpu.LOAD_CLEAR), wgpu.STORE_STORE }
  let pass = wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  renderpass.setpipeline g pass renderer.pipeline
  renderpass.setvertexbuffer g pass 0 renderer.instances 0 wgpu.WHOLE_SIZE
  var i = 0
  while i < batch.count {
    var groupid = batch.groups[i].id
    var j = i + 1
    while j < batch.count && (batch.groups[j].id == 0 || groupid == 0 || batch.groups[j].id == groupid) {
      if groupid == 0 then groupid = batch.groups[j].id
      j = j + 1
    }
    renderpass.setbindgroup g pass 0 (if groupid == 0 then fallback else wgpu.BindGroup { groupid })
    renderpass.draw g pass 6 (u32 (j - i)) 0 (u32 i)
    i = j
  }
  renderpass.end g pass
  let commands = wgpu.commandencoder.finish g encoder
  wgpu.queue.submit g renderer.queue commands
  wgpu.commandbuffer.release g commands
  renderpass.release g pass
  wgpu.commandencoder.release g encoder
  batch.cleared = true
  batch.count = 0
}
