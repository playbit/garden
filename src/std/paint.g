-- std.paint: draws in order become instances and passes, in linear
-- Display P3, on a texture view the caller owns (docs/ui_plan.md 3.1). It
-- knows a box, an image, a glyph and an outline, each inside a clip, and
-- nothing of nodes, time or clients. A cell has one painter: its
-- pipeline, the instances staged for the part being drawn and the
-- textures made with it are this library's, and nothing else is kept
-- from one frame to the next.
--
--     std.paint.start g device queue format     once, with the cell's device
--     std.paint.begin g screen rounds           a frame onto a target of that size and scale
--     std.paint.box clip box fill dim           draws, in order: box, image, glyph, contour,
--                                               std.paint.glyphs.run and std.paint.emoji.run
--     if !std.paint.room n then std.paint.part g view     before n draws the buffer has no room for
--     std.paint.part g view                     the last part: the frame is on view

-- The pipeline's two stages. screen is the target's size in pixels, how
-- many pixels a unit of the scene is, and the frame's rounded clips. An instance is rect, the quad on the target in units, x0,
-- y0, x1, y1, already cut to its clip; box, the shape's own x, y, w, h;
-- its corners' radii, from the top left clockwise; colors, the straight
-- RGBA16Float fill and border; params, the border's width and a
-- shadow's blur; source, the
-- texel at the box's origin and how many texels a unit steps; limit, the
-- part of the texture the box may read, x0, y0, x1, y1; and kind, which
-- is the draw (box, image, glyph or outline) with the DIM bit, then the
-- rounded clip the draw is inside, 0 for none. Everything is in units
-- but the texels: the fragment stage multiplies by the scale and finds
-- how much of each pixel a shape covers.
--
-- cover is how much of a pixel a box covers, as an area: the part of
-- the pixel inside the box's rectangle, less, for each corner, what of
-- the pixel lies in the corner's square outside its arc. inside is the
-- area within an arc of a rectangle in that square, measured from the
-- arc's centre: a full-height part, then the part under the arc, which
-- under finds as the trapezoid under the arc's chord and the bow between
-- chord and arc. A radius is cut to half the box's shorter side. The
-- result is the area to a binary32's rounding, about the radius in
-- pixels over 8 million (tests.canvas). A border is the
-- band between the box and the box inset by its width, drawn over the
-- fill. An image's pixel is the mean of the texels it covers, each by
-- how much of it the pixel covers, up to 16 a side; past that, 16 spread
-- evenly. DIM preserves alpha and halves P3 luminance.
--
-- blurred is a box with a blur, a shadow: how much of its shape a pixel
-- sees through a Gaussian of that deviation, a pixel's own width added
-- to it as a twelfth of the variance. The rectangle is a product of
-- error functions, erf a five-term fit good to 1.5e-7. From it goes,
-- for each corner with a radius, the notch its arc cuts off, as two
-- integrals (notch), the notch's halves either side of its diagonal:
-- each along one side, the other in closed form, by five-point
-- Gauss-Legendre over up to three intervals, cut where the pixel is and
-- where the arc meets the diagonal, within three and a half deviations
-- of the pixel. A radius is cut as cover cuts it. Against the
-- Gaussian's integral summed numerically it is within 0.00054 of full
-- coverage for a blur of a pixel or more, 0.00215 for half a pixel and
-- 0.01381 for a quarter (tests.canvas).
const SHADER str = "struct Round {\n    rect: vec4f,\n    radii: vec4f,\n};\nstruct Screen {\n    size: vec2f,\n    scale: f32,\n    pad: f32,\n    origin: vec2f,\n    rounds: array<Round, 23>,\n};\n@group(0) @binding(0) var<uniform> screen: Screen;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Quad {\n    @builtin(position) position: vec4f,\n    @location(0) @interpolate(flat) box: vec4f,\n    @location(1) @interpolate(flat) radii: vec4f,\n    @location(2) @interpolate(flat) colors: vec4u,\n    @location(3) @interpolate(flat) params: vec4f,\n    @location(4) @interpolate(flat) source: vec4f,\n    @location(5) @interpolate(flat) limit: vec4f,\n    @location(6) @interpolate(flat) kind: vec4u,\n};\n@vertex\nfn vs(@builtin(vertex_index) v: u32, @location(0) rect: vec4f, @location(1) box: vec4f, @location(2) radii: vec4f, @location(3) colors: vec4u, @location(4) params: vec4f, @location(5) source: vec4f, @location(6) limit: vec4f, @location(7) kind: vec4u) -> Quad {\n    let x = (select(rect.x, rect.z, v == 1u || v == 4u || v == 5u) - screen.origin.x) * screen.scale;\n    let y = (select(rect.y, rect.w, v == 2u || v == 3u || v == 5u) - screen.origin.y) * screen.scale;\n    var q: Quad;\n    q.position = vec4f(x / screen.size.x * 2.0 - 1.0, 1.0 - y / screen.size.y * 2.0, 0.0, 1.0);\n    q.box = box;\n    q.radii = radii;\n    q.colors = colors;\n    q.params = params;\n    q.source = source;\n    q.limit = limit;\n    q.kind = kind;\n    return q;\n}\nfn under(a: f32, b: f32, r: f32) -> f32 {\n    let ya = sqrt(max((r - a) * (r + a), 0.0));\n    let yb = sqrt(max((r - b) * (r + b), 0.0));\n    let t = 2.0 * asin(min(length(vec2f(b - a, ya - yb)) / (2.0 * r), 1.0));\n    let bow = select(t - sin(t), t * t * t * (1.0 - t * t * 0.05) / 6.0, t < 0.25);\n    return (b - a) * (ya + yb) * 0.5 + r * r * bow * 0.5;\n}\nfn inside(lo: vec2f, hi: vec2f, r: f32) -> f32 {\n    let a = clamp(sqrt(max((r - hi.y) * (r + hi.y), 0.0)), lo.x, hi.x);\n    let b = clamp(sqrt(max((r - lo.y) * (r + lo.y), 0.0)), lo.x, hi.x);\n    return (hi.y - lo.y) * (a - lo.x) + under(a, b, r) - lo.y * (b - a);\n}\nfn cover(p: vec2f, half: vec2f, radii: vec4f) -> f32 {\n    let lo = max(p - vec2f(0.5), -half);\n    let hi = min(p + vec2f(0.5), half);\n    if (hi.x <= lo.x || hi.y <= lo.y) {\n        return 0.0;\n    }\n    var area = (hi.x - lo.x) * (hi.y - lo.y);\n    if (all(radii <= vec4f(0.0))) {\n        return area;\n    }\n    for (var i = 0u; i < 4u; i++) {\n        let r = min(radii[i], min(half.x, half.y));\n        if (r <= 0.0) {\n            continue;\n        }\n        let s = vec2f(select(-1.0, 1.0, i == 1u || i == 2u), select(-1.0, 1.0, i >= 2u));\n        let c = s * (half - vec2f(r));\n        let u = (lo - c) * s;\n        let v = (hi - c) * s;\n        let near = max(min(u, v), vec2f(0.0));\n        let far = min(max(u, v), vec2f(r));\n        if (far.x <= near.x || far.y <= near.y) {\n            continue;\n        }\n        area -= (far.x - near.x) * (far.y - near.y) - inside(near, far, r);\n    }\n    return clamp(area, 0.0, 1.0);\n}\nfn erf(x: f32) -> f32 {\n    let a = abs(x);\n    let t = 1.0 / (1.0 + 0.3275911 * a);\n    let y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);\n    return sign(x) * y;\n}\nfn notch(a: f32, d: f32, r: f32, s: f32, k: f32) -> f32 {\n    if (a < -3.5 * s || a > r + 3.5 * s) {\n        return 0.0;\n    }\n    let t0 = max(d - 3.5 * s, 0.0);\n    let t1 = min(d + 3.5 * s, r);\n    if (t1 <= t0) {\n        return 0.0;\n    }\n    var gl = array<vec2f, 5>(vec2f(-0.9061798459, 0.2369268851), vec2f(-0.5384693101, 0.4786286705), vec2f(0.0, 0.5688888889), vec2f(0.5384693101, 0.4786286705), vec2f(0.9061798459, 0.2369268851));\n    let peak = r * 0.2928932188;\n    var cut = array<f32, 4>(t0, clamp(min(d, peak), t0, t1), clamp(max(d, peak), t0, t1), t1);\n    let base = erf(-a * k);\n    var sum = 0.0;\n    for (var j = 0u; j < 3u; j++) {\n        let lo = cut[j];\n        let hi = cut[j + 1u];\n        if (hi <= lo) {\n            continue;\n        }\n        var acc = 0.0;\n        for (var i = 0u; i < 5u; i++) {\n            let t = lo + (hi - lo) * (gl[i].x + 1.0) * 0.5;\n            let m = select(r - sqrt(max(r * r - (r - t) * (r - t), 0.0)), t, t < peak);\n            let e = (t - d) * k;\n            acc += gl[i].y * exp(-e * e) * (erf((m - a) * k) - base);\n        }\n        sum += acc * (hi - lo);\n    }\n    return sum * k * 0.1410473959;\n}\nfn blurred(p: vec2f, half: vec2f, radii: vec4f, sigma: f32) -> f32 {\n    let s = sqrt(sigma * sigma + 0.0833333333);\n    let k = 0.7071067812 / s;\n    let r = min(radii, vec4f(min(half.x, half.y)));\n    let left = half.x + p.x;\n    let right = half.x - p.x;\n    let top = half.y + p.y;\n    let bottom = half.y - p.y;\n    var v = 0.25 * (erf(left * k) + erf(right * k)) * (erf(top * k) + erf(bottom * k));\n    if (r.x > 0.0) {\n        v -= notch(left, top, r.x, s, k) + notch(top, left, r.x, s, k);\n    }\n    if (r.y > 0.0) {\n        v -= notch(right, top, r.y, s, k) + notch(top, right, r.y, s, k);\n    }\n    if (r.z > 0.0) {\n        v -= notch(right, bottom, r.z, s, k) + notch(bottom, right, r.z, s, k);\n    }\n    if (r.w > 0.0) {\n        v -= notch(left, bottom, r.w, s, k) + notch(bottom, left, r.w, s, k);\n    }\n    return clamp(v, 0.0, 1.0);\n}\nstruct Axis {\n    first: i32,\n    n: u32,\n    a: f32,\n    b: f32,\n    stride: f32,\n};\nfn axis(center: f32, step: f32, lo: f32, hi: f32) -> Axis {\n    var s: Axis;\n    s.a = clamp(center - step * 0.5, lo, hi);\n    s.b = clamp(center + step * 0.5, lo, hi);\n    if (s.b - s.a < 0.0001) {\n        s.a = clamp(floor(center), floor(lo), max(floor(lo), ceil(hi) - 1.0));\n        s.b = s.a + 1.0;\n    }\n    s.first = i32(floor(s.a));\n    let count = i32(ceil(s.b)) - s.first;\n    s.n = u32(clamp(count, 1, 16));\n    s.stride = f32(max(count, 1)) / f32(s.n);\n    return s;\n}\nfn texel(s: Axis, i: u32) -> i32 {\n    return s.first + i32(f32(i) * s.stride);\n}\nfn weight(s: Axis, i: u32) -> f32 {\n    if (s.stride > 1.0) {\n        return 1.0;\n    }\n    let t = f32(s.first + i32(i));\n    return max(min(s.b, t + 1.0) - max(s.a, t), 0.0);\n}\nfn premultiply(c: vec4f) -> vec4f {\n    return vec4f(c.rgb * c.a, c.a);\n}\n@fragment\nfn fs(q: Quad) -> @location(0) vec4f {\n    let kind = q.kind.x & 3u;\n    let scale = screen.scale;\n    let pos = q.position.xy + screen.origin * scale;\n    let unit = pos / scale;\n    let fill = premultiply(vec4f(unpack2x16float(q.colors.x), unpack2x16float(q.colors.y)));\n    var v = fill;\n    if (kind == 3u) {\n        let step = 1.0 / (scale * q.box.zw);\n        v = fill * coverage(0u, (unit - q.box.xy) / q.box.zw, vec2f(step.x, 0.0), vec2f(0.0, step.y));\n    } else if (kind == 0u && q.params.y > 0.0) {\n        let half = q.box.zw * 0.5 * scale;\n        v = fill * blurred(pos - (q.box.xy * scale + half), half, q.radii * scale, q.params.y * scale);\n    } else {\n        var paint = fill;\n        if (kind != 0u) {\n            let at = q.source.xy + (unit - q.box.xy) * q.source.zw;\n            let ax = axis(at.x, q.source.z / scale, q.limit.x, q.limit.z);\n            let ay = axis(at.y, q.source.w / scale, q.limit.y, q.limit.w);\n            var sum = vec4f(0.0);\n            var wx = 0.0;\n            for (var i = 0u; i < ax.n; i++) {\n                wx += weight(ax, i);\n            }\n            var wy = 0.0;\n            for (var j = 0u; j < ay.n; j++) {\n                let y = weight(ay, j);\n                wy += y;\n                for (var i = 0u; i < ax.n; i++) {\n                    let t = textureLoad(image, vec2i(texel(ax, i), texel(ay, j)), 0);\n                    sum += select(premultiply(t), t, (q.kind.x & 8u) != 0u) * (weight(ax, i) * y);\n                }\n            }\n            if (wx * wy <= 0.0) { discard; }\n            paint = sum / (wx * wy);\n            if (kind == 2u) { paint = fill * paint.a; }\n        }\n        let half = q.box.zw * 0.5 * scale;\n        let p = pos - (q.box.xy * scale + half);\n        let cov = cover(p, half, q.radii * scale);\n        let width = q.params.x * scale;\n        var inner = cov;\n        if (width > 0.0) {\n            inner = min(cov, cover(p, half - vec2f(width), max(q.radii * scale - vec4f(width), vec4f(0.0))));\n        }\n        let edge = premultiply(vec4f(unpack2x16float(q.colors.z), unpack2x16float(q.colors.w)));\n        v = (edge + paint * (1.0 - edge.a)) * (cov - inner) + paint * inner;\n    }\n    var inside = q.kind.y;\n    for (var j = 0u; j < 2u && inside != 0u; j++) {\n        let c = screen.rounds[(inside & 255u) - 1u];\n        let half = (c.rect.zw - c.rect.xy) * 0.5 * scale;\n        v *= cover(pos - (c.rect.xy * scale + half), half, c.radii * scale);\n        inside = inside >> 8u;\n    }\n    v *= 1.0 - q.params.z;\n    if (v.a == 0.0) { discard; }\n    if ((q.kind.x & 4u) != 0u) {\n        let grey = dot(v.rgb, vec3f(0.22897456, 0.69173852, 0.07928691)) * 0.5;\n        v = vec4f(vec3f(grey), v.a);\n    }\n    return v;\n}\n"

-- An instance as the vertex buffer holds it.
type Instance = rec
  x0 f32,
  y0 f32,
  x1 f32,
  y1 f32,
  x f32,
  y f32,
  w f32,
  h f32,
  radii arr 4 f32,
  fill u64,
  border u64,
  borderw f32,
  blur f32,
  fade f32,
  spare f32,
  srcx f32,
  srcy f32,
  stepx f32,
  stepy f32,
  limx0 f32,
  limy0 f32,
  limx1 f32,
  limy1 f32,
  kind u32,
  round u32,
  pad arr 2 u32

type QuadKind = enum#u32 BoxQuad#0 | ImageQuad#1 | GlyphQuad#2 | OutlineQuad#3

const FLAG_DIM u32 = 4

-- An image's texture holds colors that are premultiplied already: a
-- target's, which the painter drew (target).
const FLAG_PREMULTIPLIED u32 = 8

-- An instance's bytes, and how many the buffer holds: 393,216 bytes,
-- one write command of the wire. Were every instance of a part to read
-- another texture than the one before it, the part's draws would be
-- 3,072 pairs of commands of 32 bytes, under a quarter of what the
-- library's batch holds (std.wgpu.room).
const INSTANCE int = 128

const INSTANCES int = 3072
const STAGED int = 393216

-- The target's size in pixels and how many pixels a unit is.
type Screen = rec w f32, h f32, scale f32

-- A rounded clip: a rectangle in units and its corners' radii.
type Round = rec
  x0 f32,
  y0 f32,
  x1 f32,
  y1 f32,
  radii arr 4 f32

-- How many rounded clips a frame's draws may be inside, and the bytes of
-- the shader's uniform: the screen and the frame's origin, then the
-- clips.
const ROUNDS int = 23

const UNIFORM int = 768

-- The instances staged for the part being drawn, the texture each
-- reads, the frame's screen and origin, and how much is taken from the
-- draws that follow (fade). A part is drawn before the buffer is
-- filled again, and each part after the first loads the target, which
-- keeps the draws' order across parts.
type Batch = rec
  staged arr 393216 byte,
  groups arr 3072 wgpu.BindGroup,
  count int,
  cleared bool,
  screen Screen,
  ox f32,
  oy f32,
  fade f32

global batch Batch

-- The cell's painter: sent is the uniform as the shader has it, its
-- first sentlen bytes.
type Renderer = rec
  device wgpu.Device,
  queue wgpu.Queue,
  pipeline wgpu.RenderPipeline,
  layout wgpu.BindGroupLayout,
  screen wgpu.Buffer,
  instances wgpu.Buffer,
  sent arr 768 byte,
  sentlen int,
  format u32

global renderer Renderer

-- A Memory object kept mapped: its handle and its view, which go
-- together (docs/lang.md 2, "Binding and references"). A map asks sv
-- and installs the object's pages, so what is read again is mapped once
-- and kept so: a colour font's bytes here, and what a scene's host keeps
-- of its clients.
type Mapped = rec mem cap Memory, bytes view byte in mem

-- A texture a draw reads, and the bind group that has it beside the
-- uniform.
type Texture = rec texture wgpu.Texture, view wgpu.TextureView, group wgpu.BindGroup

-- A texel of nothing: what a part whose draws read no texture is drawn
-- with, since a pass needs one bound.
global blank Texture

-- The painter made on the cell's device, for targets of format.
fn start g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, format u32 = {
  let module = outline.gpu.module g device SHADER
  var buffers = arr 1 wgpu.VertexBufferLayout
  buffers[0] = wgpu.VertexBufferLayout { u64 INSTANCE, wgpu.STEP_INSTANCE, 8 }
  var attributes = arr 8 wgpu.VertexAttribute
  attributes[0] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 0, 0 }
  attributes[1] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 16, 1 }
  attributes[2] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 32, 2 }
  attributes[3] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X4, 48, 3 }
  attributes[4] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 64, 4 }
  attributes[5] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 80, 5 }
  attributes[6] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 96, 6 }
  attributes[7] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X4, 112, 7 }
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 wgpu.ColorTargetState
  targets[0] = wgpu.ColorTargetState { format, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  let pipeline = wgpu.device.createrenderpipeline g device wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..1] attributes[0..8] "fs" targets[0..1]
  let screen = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 UNIFORM, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  wgpu.shadermodule.release g module
  renderer = Renderer { format = format, device = device, queue = queue, pipeline = pipeline, layout = wgpu.renderpipeline.getbindgrouplayout g pipeline 0, screen = screen, instances = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 STAGED, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST } }
  var texel = arr 8 byte
  blank = picture g 1 1 wgpu.FORMAT_RGBA16FLOAT texel
}

-- A frame onto a target of s, inside the rounded clips rounds, at most
-- ROUNDS, which a Clip names by its place among them from 1: nothing
-- staged, the target not cleared yet, nothing faded, and the screen and
-- the clips sent to the shader when they are not what it has.
fn begin g ref wgpu.Gpu, s Screen, rounds slice Round = beginat g s 0 0 rounds

-- As begin, onto a target that is the part of the frame from ox, oy on,
-- in units: a draw at ox, oy is at the target's first pixel. The origin
-- is a whole number of pixels, so that a pixel of the target is a pixel
-- of the frame.
fn beginat g ref wgpu.Gpu, s Screen, ox f32, oy f32, rounds slice Round = {
  assert rounds.len <= ROUNDS
  batch.count = 0
  batch.cleared = false
  batch.screen = s
  batch.ox = ox
  batch.oy = oy
  batch.fade = 0
  var uniform = arr 768 byte
  store uniform 0 s
  store uniform 16 ox
  store uniform 20 oy
  for i in 0..rounds.len { store uniform (32 + 32 * i) rounds[i] }
  let n = 32 + 32 * rounds.len
  var same = n == renderer.sentlen
  for i in 0..n { if uniform[i] != renderer.sent[i] then same = false }
  if same then return
  wgpu.queue.writebuffer g renderer.queue renderer.screen 0 uniform[0..n]
  renderer.sent = uniform
  renderer.sentlen = n
}

-- How much is taken from every draw from now on, 0 for nothing and 1
-- for all of it: what is drawn is multiplied by what is left.
fn fade v f32 = { batch.fade = v }

-- A texture of w by h pixels that a frame is painted onto (beginat, then
-- part onto its view) and that a later draw reads as an image whose
-- colors are premultiplied (FLAG_PREMULTIPLIED).
fn target g ref wgpu.Gpu, w u32, h u32 -> Texture = {
  let texture = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { wgpu.Extent3D { w, h, 1 }, renderer.format, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_TEXTURE_BINDING }
  let view = wgpu.texture.createview g texture
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = renderer.screen, size = u64 UNIFORM }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = view }
  Texture { texture = texture, view = view, group = wgpu.device.createbindgroup g renderer.device renderer.layout entries[0..2] }
}

-- A texture of w by h in format, its rows bytes.
fn picture g ref wgpu.Gpu, w u32, h u32, format u32, bytes view byte -> Texture = {
  let size = wgpu.Extent3D { w, h, 1 }
  let hdr = format == wgpu.FORMAT_RGBA16FLOAT
  let texture = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { size, format, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST }
  wgpu.queue.writetexture g renderer.queue wgpu.TexelCopyTextureInfo { texture = texture } bytes wgpu.TexelCopyBufferLayout { 0, w * (if hdr then 8 else 4) } size
  let view = wgpu.texture.createview g texture
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = renderer.screen, size = u64 UNIFORM }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = view }
  Texture { texture = texture, view = view, group = wgpu.device.createbindgroup g renderer.device renderer.layout entries[0..2] }
}

-- Where a draw may go: a rectangle in units, x0, y0 to x1, y1, and the
-- rounded clips of the frame's it is inside (begin): round's low eight
-- bits are one's place among them from 1, 0 for none, and the eight
-- above them another's, which the first is inside.
type Clip = rec
  x0 f32,
  y0 f32,
  x1 f32,
  y1 f32,
  round int

fn low a f32, b f32 -> f32 = if a < b then a else b
fn high a f32, b f32 -> f32 = if a > b then a else b
fn clipto k Clip, x f32, y f32, w f32, h f32 -> Clip = Clip { high k.x0 x, high k.y0 y, low k.x1 (x + w), low k.y1 (y + h), k.round }

-- A box's shape: its rectangle in units, its corners' radii from the
-- top left clockwise, and its border, a band of borderw inside its edge.
-- One with a blur is the shape seen through a Gaussian of that standard
-- deviation in units, a shadow: its fill alone, and no border.
type Box = rec
  x f32,
  y f32,
  w f32,
  h f32,
  radii arr 4 f32,
  border u64,
  borderw f32,
  blur f32

-- How far a shape's quad reaches past the shape, in pixels: a pixel whose
-- centre is outside the shape may still be partly covered. Just under
-- half, so that a shape that ends on a pixel's edge shades no pixel
-- beyond it.
const MARGIN f32 = 0.4921875

-- How many standard deviations of a blur a quad reaches past its shape:
-- what is left beyond is under a four-thousandth of the fill.
const REACH f32 = 3.5

-- The quad of a shape at x, y of w by h, cut to its clip: false when the
-- clip leaves nothing of it. A blurred shape's reaches REACH of its blur
-- further, and a pixel more for the pixel's own width, which the shader
-- adds to the blur.
fn quad k Clip, x f32, y f32, w f32, h f32, q Instance, group wgpu.BindGroup -> bool = {
  let m = if q.blur > 0 then REACH * q.blur + (MARGIN + 1) / batch.screen.scale else MARGIN / batch.screen.scale
  let b = clipto k (x - m) (y - m) (w + 2 * m) (h + 2 * m)
  if b.x0 >= b.x1 || b.y0 >= b.y1 || w <= 0 || h <= 0 then return false
  var v = q
  v.x0 = b.x0
  v.y0 = b.y0
  v.x1 = b.x1
  v.y1 = b.y1
  v.x = x
  v.y = y
  v.w = w
  v.h = h
  v.round = u32 k.round
  v.fade = batch.fade
  store batch.staged[0..STAGED] (batch.count * INSTANCE) v
  batch.groups[batch.count] = group
  batch.count = batch.count + 1
  true
}

-- A box filled with fill.
fn box k Clip, b Box, fill u64, dim u32 = {
  if fill >> 48 == 0 && (b.blur > 0 || b.borderw <= 0 || b.border >> 48 == 0) then return
  let _ = quad k b.x b.y b.w b.h Instance { radii = b.radii, fill = fill, border = b.border, borderw = b.borderw, blur = b.blur, kind = u32 BoxQuad | dim } wgpu.BindGroup { }
}

-- The part of a texture a box shows, in its texels.
type Source = rec
  x f32,
  y f32,
  w f32,
  h f32

-- A box filled with the part source of group's texture.
fn image k Clip, b Box, source Source, group wgpu.BindGroup, dim u32 = {
  let _ = quad k b.x b.y b.w b.h Instance { radii = b.radii, border = b.border, borderw = b.borderw, srcx = source.x, srcy = source.y, stepx = source.w / b.w, stepy = source.h / b.h, limx0 = source.x, limy0 = source.y, limx1 = source.x + source.w, limy1 = source.y + source.h, kind = u32 ImageQuad | dim } group
}

-- A glyph of a fixed-cell face, group's atlas, its ink color.
fn glyph k Clip, x f32, baseline f32, face text.Face, placed text.Glyph, color u64, group wgpu.BindGroup, dim u32 = {
  let u = f32 (int placed.id * face.cellw)
  let _ = quad k (x + f32 placed.x) (baseline + f32 placed.y) (f32 face.cellw) (f32 face.cellh) Instance { fill = color, srcx = u, stepx = 1, stepy = 1, limx0 = u, limx1 = u + f32 face.cellw, limy1 = f32 face.cellh, kind = u32 GlyphQuad | dim } group
}

-- The least an outline's box may be across, in pixels, to be drawn: a
-- smaller one covers under a thousandth of any pixel, and the shader's
-- step across it leaves what a binary32 holds as the box nears nothing.
const SPECK f32 = 0.0009765625

-- A prepared outline, group's texture, over box from x, y, in ink. Its
-- quad reaches a pixel past the box, where an edge on the box's side
-- still covers part of a pixel.
fn contour k Clip, x f32, y f32, box outline.Bounds, ink u64, group wgpu.BindGroup, dim u32 = {
  if box.w * batch.screen.scale < SPECK || box.h * batch.screen.scale < SPECK then return
  let m = 1 / batch.screen.scale
  let b = clipto k (x + box.x - m) (y + box.y - m) (box.w + 2 * m) (box.h + 2 * m)
  if b.x0 >= b.x1 || b.y0 >= b.y1 then return
  store batch.staged[0..STAGED] (batch.count * INSTANCE) Instance { x0 = b.x0, y0 = b.y0, x1 = b.x1, y1 = b.y1, x = x + box.x, y = y + box.y, w = box.w, h = box.h, fill = ink, fade = batch.fade, kind = u32 OutlineQuad | dim, round = u32 k.round }
  batch.groups[batch.count] = group
  batch.count = batch.count + 1
}

-- Whether the buffer has room for n more draws.
fn room n int -> bool = batch.count + n <= INSTANCES

-- The part staged drawn onto view: the instances, and a pass that loads
-- what the parts before it drew.
fn part g ref wgpu.Gpu, view wgpu.TextureView = {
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
    renderpass.setbindgroup g pass 0 (if groupid == 0 then blank.group else wgpu.BindGroup { groupid })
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

-- A placed glyph of a run, as std.paint.glyphs.run and
-- std.paint.emoji.draw read it: twelve bytes, the glyph's id, then its
-- baseline origin's x and y in 26.6 units (cell/scene.h, struct
-- scene_placement).
const PLACEMENT int = 12

-- A texture given back.
fn release g ref wgpu.Gpu, t Texture = {
  wgpu.bindgroup.release g t.group
  wgpu.textureview.release g t.view
  wgpu.texture.release g t.texture
}
