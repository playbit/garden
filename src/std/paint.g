-- std.paint: draws in order become instances and passes, in encoded
-- extended Display P3, on a texture view the caller owns (docs/scene.md 3.1). It
-- knows a box, an image and an outline, each inside a clip, and
-- nothing of nodes, time or clients. A cell has one painter: its
-- pipeline, the instances staged for the part being drawn and the
-- textures made with it are this library's, and nothing else is kept
-- from one frame to the next.
--
--     std.paint.start g device queue format     once, with the cell's device
--     std.paint.begin g screen rounds           a frame onto a target of that size and scale
--     std.paint.box clip box fill dim           draws, in order: box, image, contour,
--                                               std.paint.glyphs.run and std.paint.emoji.run
--     std.paint.backdrop g under clip box blur tint turn     a box of what is under it on
--                                               the target under, blurred: glass, in TURNS turns
--     if !std.paint.room n then std.paint.part g view     before n draws the buffer has no room for
--     std.paint.part g view                     the last part: the frame is on view

-- The pipeline's two stages. screen gives the target size in pixels,
-- the pixels per scene unit and the frame's rounded clips. An instance's
-- rect is the clipped quad on the target, in units. Its box gives the
-- shape's four original edges in device pixels. For an analytic outline
-- it gives the origin and extent in units for mapping to the outline.
-- radii are the corner radii clockwise from top left, colors the straight
-- RGBA16Float fill and border, and params the border width and shadow
-- blur in units. source holds the texel at the origin and the texels per
-- unit, or the four numbers of another pipeline (shade). limit holds the
-- texture edges the draw may read. kind identifies the box, image
-- or outline, its DIM bit and the rounded clips it is inside.
-- The vertex stage drops a clip when the entire quad fits between
-- its corners, leaving only clips that may affect pixel coverage.
--
-- The fragment stage fs handles plain fills directly. Otherwise shaded
-- is the pixel of a shape filled with a premultiplied color, which a
-- stage of another pipeline (pipeline) finds for itself.
--
-- cover is how much of a pixel a box covers, as an area: the part of
-- the pixel inside the box's rectangle, less, for each corner, what
-- the curve cuts off. Three tangent quadratics share the turn. Where
-- two radii fill a side, the halves facing it are circular arcs.
-- Each clipped segment contributes the trapezoid under its chord and
-- the signed area between chord and curve. A border is the
-- band between the box and the box inset by its width, drawn over the
-- fill. An image's pixel is the mean of the texels it covers, each by
-- how much of it the pixel covers, up to 16 a side; past that, 16 spread
-- evenly. DIM preserves alpha and halves P3 luminance.
--
-- blurred is a box with a blur, a shadow: how much of its shape a pixel
-- sees through a Gaussian of that deviation, a pixel's own width added
-- to it as a twelfth of the variance. The rectangle is a product of
-- error functions, erf a five-term fit good to 1.5e-7. From it goes,
-- for each corner with a radius, the notch its curve cuts off. When the
-- deviation covers the radius and both shoulders have room, three
-- weighted samples integrate the notch. Otherwise integrate the two
-- halves on either side of its diagonal (notch),
-- each along one side, the other in closed form, by five-point
-- Gauss-Legendre over up to three intervals, cut where the pixel is and
-- where the curve meets the diagonal, within three and a half deviations
-- of the pixel. A radius is cut as cover cuts it (tests.canvas).
const SHADER str = blob "ALH7gV9zAb5SawE94895ypnXJGjNLKfby7fmWDmj72M7"

-- Vertex translation and straight pixel transfers need none of the
-- shape, shadow or outline code. Give them a small module of their own.
const BASE str = blob "ueSyavBZGcg8Axvf9nQwTmQgvYERgmr8PbYe3TQmXPd"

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
  first u32,
  pad u32

type QuadKind = enum#u32 BoxQuad#0 | ImageQuad#1 | OutlineQuad#3

-- The bits of an instance's kind that say which QuadKind it is.
const QUAD_KIND_BITS u32 = 3

const FLAG_DIM u32 = 4

-- Shared canvas pixels are premultiplied linear P3.
const FLAG_PREMULTIPLIED u32 = 8

-- Compositing textures are both encoded and premultiplied.
const FLAG_ENCODED u32 = 24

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
-- reads and the pipeline that draws it, 0 for the painter's own, the
-- frame's screen and origin, and of the draws that follow how much is
-- taken from them (fade) and which pipeline draws them with which four
-- numbers (shade). A part is drawn before the buffer is filled again,
-- and each part after the first loads the target, which keeps the
-- draws' order across parts.
type Batch = rec
  staged arr 393216 byte,
  groups arr 3072 wgpu.BindGroup,
  pipes arr 3072 wgpu.RenderPipeline,
  pipeline wgpu.RenderPipeline,
  numbers arr 4 f32,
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
  base wgpu.ShaderModule,
  pipeline wgpu.RenderPipeline,
  canvaspixel wgpu.RenderPipeline,
  solidbox wgpu.RenderPipeline,
  contours wgpu.RenderPipeline,
  interior wgpu.RenderPipeline,
  copypatch wgpu.RenderPipeline,
  compositebox wgpu.RenderPipeline,
  composite wgpu.RenderPipeline,
  compositepixel wgpu.RenderPipeline,
  present wgpu.RenderPipeline,
  layout wgpu.BindGroupLayout,
  plan wgpu.PipelineLayout,
  screen wgpu.Buffer,
  instances wgpu.Buffer,
  sent arr 768 byte,
  sentlen int,
  format u32

global renderer Renderer

-- A Memory object kept mapped: its handle and its view, which go
-- together (docs/lang.md 2, "Binding and references"). A map asks Bedrock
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

-- The painter made on the cell's device, for targets of format. Its
-- layout is written out, the uniform and a texture a shader loads, and
-- is no pipeline's own: a bind group made with it serves every
-- pipeline of the painter's (pipeline).
-- On a small device keep large solid fills out of the general
-- fragment program. Other devices retain the single mixed batch.
fn start g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, format u32 = {
  var entries = arr 2 wgpu.BindGroupLayoutEntry
  entries[0] = wgpu.BindGroupLayoutEntry { binding = 0, visibility = wgpu.STAGE_VERTEX + wgpu.STAGE_FRAGMENT, buffer = wgpu.BINDING_UNIFORM }
  entries[1] = wgpu.BindGroupLayoutEntry { binding = 1, visibility = wgpu.STAGE_FRAGMENT, texture = wgpu.SAMPLE_FLOAT }
  var layouts = arr 1 wgpu.BindGroupLayout
  layouts[0] = wgpu.device.createbindgrouplayout g device entries[0..2]
  let screen = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 UNIFORM, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  renderer = Renderer { format = format, device = device, queue = queue, layout = layouts[0], plan = wgpu.device.createpipelinelayout g device layouts[0..1], screen = screen, instances = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 STAGED, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST } }
  renderer.base = wgpu.device.createshadermodule g device BASE
  if outline.gpu.compact g then {
    renderer.pipeline = pipeline g "" "imageBox"
    renderer.canvaspixel = stages g renderer.base "vs" "canvasPixel" false
    renderer.contours = pipeline g "" "outlineInk"
    renderer.solidbox = pipeline g "" "solidBox"
    renderer.interior = stages g renderer.base "fillVertex" "fillInterior" false
  } else renderer.pipeline = pipeline g "" "fs"
  var texel = arr 8 byte
  blank = picture g 1 1 wgpu.FORMAT_RGBA16FLOAT texel
}

-- A pipeline of the painter's: its instances, its layout and its
-- vertex stage, and the fragment stage named entry of its shader with
-- more after it. The painter's own is fs, with nothing more. Another's
-- stage, an effect's (std.fx), finds a fill for the pixel and gives it
-- to the shader's shaded, which makes of it what fs makes of an
-- instance's color: so every shape, clip, fade and border is that
-- pipeline's too.
fn pipeline g ref wgpu.Gpu, more str, entry str -> wgpu.RenderPipeline = makepipeline g more entry false

fn makepipeline g ref wgpu.Gpu, more str, entry str, replace bool -> wgpu.RenderPipeline = {
  var code = buffer byte
  for c in BASE { push code c }
  for c in SHADER { push code c }
  for c in more { push code c }
  let module = outline.gpu.module g renderer.device code[0..code.len]
  let made = stages g module "vs" entry replace
  wgpu.shader_module.release g module
  made
}

fn stages g ref wgpu.Gpu, module wgpu.ShaderModule, vertex str, entry str, replace bool -> wgpu.RenderPipeline = {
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
  var plan = renderer.plan
  if replace then {
    var layouts = arr 2 wgpu.BindGroupLayout
    layouts[0] = renderer.layout
    layouts[1] = renderer.layout
    plan = wgpu.device.createpipelinelayout g renderer.device layouts[0..2]
  }
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 wgpu.ColorTargetState
  targets[0] = wgpu.ColorTargetState { renderer.format, wgpu.COLOR_WRITE_ALL, (if replace then wgpu.BlendState { } else wgpu.BlendState { over, over }) }
  let made = wgpu.device.createrenderpipeline g renderer.device { layout = plan, vertex = renderer.base, fragment = module } vertex buffers[0..1] attributes[0..8] entry targets[0..1]
  if replace then wgpu.pipeline_layout.release g plan
  made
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
  batch.pipeline = wgpu.RenderPipeline { }
  for i in 0..4 { batch.numbers[i] = 0 }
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

-- The pipeline that draws every box and contour from now on, one that
-- pipeline made, and the four numbers its stage reads as the
-- instance's source: the zero pipeline, the painter's own, reads no
-- numbers. An image reads its own source and needs the default pipeline.
fn shade p wgpu.RenderPipeline, numbers arr 4 f32 = {
  batch.pipeline = p
  batch.numbers = numbers
}

-- Resolve an encoded frame into a linear display, capture or shared
-- texture. All draws, including the pointer, are already on source.
fn present g ref wgpu.Gpu, source Texture, view wgpu.TextureView = {
  if renderer.present.id == 0 then renderer.present = stages g renderer.base "vs" "present" false
  let w = batch.screen.w / batch.screen.scale
  let h = batch.screen.h / batch.screen.scale
  assert batch.count == 0
  batch.cleared = false
  shade renderer.present (arr 4 f32)
  let _ = quad Clip { 0, 0, w, h, 0 } { w = w, h = h } { } source.group
  part g view
  shade { } (arr 4 f32)
}

-- A texture of w by h pixels that a frame is painted onto (beginat, then
-- part onto its view) and that a later draw reads as an image whose
-- colors are premultiplied in encoded P3 (FLAG_ENCODED).
fn target g ref wgpu.Gpu, w u32, h u32 -> Texture = bound g (wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { wgpu.Extent3D { w, h, 1 }, renderer.format, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_TEXTURE_BINDING })

-- A texture of the painter's device as a draw reads it: its view, and
-- the bind group that has it beside the uniform.
fn bound g ref wgpu.Gpu, texture wgpu.Texture -> Texture = {
  let view = wgpu.texture.createview g texture
  Texture { texture = texture, view = view, group = viewgroup g view }
}

fn viewgroup g ref wgpu.Gpu, view wgpu.TextureView -> wgpu.BindGroup = {
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = renderer.screen, size = u64 UNIFORM }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = view }
  wgpu.device.createbindgroup g renderer.device renderer.layout entries[0..2]
}

-- A texture of w by h pixels that shows the one another program draws
-- and shares under the handle id, gen, on the stream this program
-- named name (std.wgpu.shared.show): an image whose colors are
-- premultiplied (FLAG_PREMULTIPLIED), nothing until a picture comes.
fn shown g ref wgpu.Gpu, name u32, id u32, gen u32, w u32, h u32 -> Texture = bound g (wgpu.shared.show g renderer.device name id gen w h)

-- A texture of w by h in format, its rows bytes.
fn picture g ref wgpu.Gpu, w u32, h u32, format u32, bytes view byte -> Texture = {
  let size = wgpu.Extent3D { w, h, 1 }
  let hdr = format == wgpu.FORMAT_RGBA16FLOAT
  let texture = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { size, format, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST }
  wgpu.queue.writetexture g renderer.queue { texture = texture } bytes wgpu.TexelCopyBufferLayout { 0, w * (if hdr then 8 else 4) } size
  bound g texture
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

-- Where the corner of radius r meets a side. The two radii are
-- already limited to half the shorter side. Divide any spare length
-- in proportion to them, as reach does in paint.wgsl.
fn cornerreach r float, side float, adjacent float -> float = {
  if r <= 0 then return 0
  let room = side / (r + adjacent)
  r * (if room > 1.308 then 1.308 else if room <= 1.000001 then 1 else room)
}

-- Inset from the horizontal edge at distance x from a corner.
-- At the diagonal the halves
-- meet on the circle, so either can be circular independently.
-- Keep the control points in step with corner in paint.wgsl.
fn cornerheight x float, r float, w float, h float, horizontal float, vertical float -> float = {
  if r <= 0 || x >= 1.308 * r then return 0
  let a = if x < 0.2928932188134525 * r then cornerreach r h vertical else cornerreach r w horizontal
  if x >= a then return 0
  if a <= r then return r - math.sqrt (x * (2 * r - x))
  let f = (a - r) / (0.308 * r)
  let b = r * (0.733325 + f * (0.7632 - 0.733325))
  let join = 0.498416 + f * (0.4163 - 0.498416)
  let d = (1.17157287525381 * r - b * (1 - join)) / (2 + 2 * join)
  let cx = b + join * (d - b)
  let cy = join * d
  if x <= cy then {
    let t = math.sqrt (x / cy)
    return a + t * (2 * (b - a) + t * (a - 2 * b + cx))
  }
  if x >= cx then {
    let t = (a - x) / (a - b + math.sqrt ((a - b) * (a - b) - (a - x) * (a - 2 * b + cx)))
    return cy * t * t
  }
  let t = (cx - x) / (cx - d + math.sqrt ((cx - d) * (cx - d) - (cx - x) * (cx - 2 * d + cy)))
  cy + t * (2 * (d - cy) + t * (cy - 2 * d + cx))
}

-- A box's shape: its rectangle in units, its corners' radii from the
-- top left clockwise, and its border, a band of borderw inside its edge.
-- One with a blur is the shape seen through a Gaussian of that standard
-- deviation in units, a shadow: its fill alone, and no border. A snapped
-- box carries its independently rounded edges in pixels.
type Box = rec
  x f32,
  y f32,
  w f32,
  h f32,
  radii arr 4 f32,
  border u64,
  borderw f32,
  blur f32,
  pixels opt Edges

-- Each edge in device pixels, before the viewport clips the quad. A far
-- edge can be on screen while the opposite edge exceeds binary32 precision.
type Edges = rec
  left f32,
  top f32,
  right f32,
  bottom f32

fn edges b Box, scale f32 -> Edges = {
  if let p = b.pixels then return p
  Edges { b.x * scale, b.y * scale, f32 ((float b.x + float b.w) * float scale), f32 ((float b.y + float b.h) * float scale) }
}

-- Intersect the original edges with a clip in units, including margin m.
fn cut k Clip, p Edges, scale f32, m f32 -> Clip = Clip { high k.x0 (p.left / scale - m), high k.y0 (p.top / scale - m), low k.x1 (p.right / scale + m), low k.y1 (p.bottom / scale + m), k.round }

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
fn quad k Clip, shape Box, q Instance, group wgpu.BindGroup -> bool = {
  let m = if q.blur > 0 then REACH * q.blur + (MARGIN + 1) / batch.screen.scale else MARGIN / batch.screen.scale
  let p = edges shape batch.screen.scale
  let b = cut k p batch.screen.scale m
  if b.x0 >= b.x1 || b.y0 >= b.y1 || p.right <= p.left || p.bottom <= p.top then return false
  var v = q
  v.x0 = b.x0
  v.y0 = b.y0
  v.x1 = b.x1
  v.y1 = b.y1
  v.x = p.left
  v.y = p.top
  v.w = p.right
  v.h = p.bottom
  v.round = u32 k.round
  v.fade = batch.fade
  assert batch.pipeline.id == 0 || v.kind & QUAD_KIND_BITS == u32 BoxQuad
  if batch.pipeline.id != 0 then {
    v.srcx = batch.numbers[0]
    v.srcy = batch.numbers[1]
    v.stepx = batch.numbers[2]
    v.stepy = batch.numbers[3]
  }
  store batch.staged[0..STAGED] (batch.count * INSTANCE) v
  batch.groups[batch.count] = group
  batch.pipes[batch.count] = if batch.pipeline.id == 0 && v.kind & QUAD_KIND_BITS == u32 BoxQuad then renderer.solidbox else batch.pipeline
  batch.count = batch.count + 1
  true
}

-- Four disjoint strips. Only the raster bounds change, so texture
-- coordinates, shadows and rounded clips still use the original box.
fn strip k Clip, hole Clip, side int -> Clip = {
  var p = k
  if side == 0 then p.y1 = low p.y1 hole.y0 else if side == 1 then p.y0 = high p.y0 hole.y1 else {
    p.y0 = high p.y0 hole.y0
    p.y1 = low p.y1 hole.y1
    if side == 2 then p.x1 = low p.x1 hole.x0 else p.x0 = high p.x0 hole.x1
  }
  p
}

-- Draw only the rectangle known to be fully covered. Its four
-- surrounding strips still use the original box and clip equations.
fn interior k Clip, b Box, fill u64 = {
  if quad k b { fill = fill } { } then batch.pipes[batch.count - 1] = renderer.interior
}

-- A box filled with fill.
fn box k Clip, b Box, fill u64, dim u32 = {
  if fill >> 48 == 0 && (b.blur > 0 || b.borderw <= 0 || b.border >> 48 == 0) then return
  let _ = quad k b { radii = b.radii, fill = fill, border = b.border, borderw = b.borderw, blur = b.blur, kind = u32 BoxQuad | dim } { }
}

-- The part of a texture a box shows, in its texels.
type Source = rec
  x f32,
  y f32,
  w f32,
  h f32

-- A box filled with the part source of group's texture.
fn image k Clip, b Box, source Source, group wgpu.BindGroup, dim u32 = {
  let _ = quad k b { radii = b.radii, border = b.border, borderw = b.borderw, srcx = source.x, srcy = source.y, stepx = source.w / b.w, stepy = source.h / b.h, limx0 = source.x, limy0 = source.y, limx1 = source.x + source.w, limy1 = source.y + source.h, kind = u32 ImageQuad | dim } group
}

const BLEND str = blob "4JsamxegggCrrLSNeJMFNHJfmwBtVfWFYRo3bpcXpGDx"

fn preparecopy g ref wgpu.Gpu = {
  if renderer.copypatch.id == 0 then renderer.copypatch = stages g renderer.base "vs" "copyPatch" false
}

fn patchbounds k Clip, b Box, s Screen, x f32, y f32 -> int, int, int, int = {
  let area = cut k (edges b s.scale) s.scale 0
  if area.x1 <= area.x0 || area.y1 <= area.y0 then return 0, 0, 0, 0
  let left = int (high 0 ((area.x0 - x) * s.scale))
  let top = int (high 0 ((area.y0 - y) * s.scale))
  let width = int (low s.w ((area.x1 - x) * s.scale + 1)) - left
  let height = int (low s.h ((area.y1 - y) * s.scale + 1)) - top
  left, top, width, height
}

-- Finish the earlier draws before reading their pixels. Copy just the
-- affected rectangle at one texel per destination pixel, then replace
-- it with the composite in a single draw. The inspector can show the
-- group at a different scale from the picture it reads.
-- A single borderless box can supply the source in the blend draw.
-- For a one-to-one texture load, clip to the picture without MARGIN.
-- A rasterizer can round it up to half a pixel and shade an extra row.
fn blend g ref wgpu.Gpu, under Texture, k Clip, b Box, src Source, group wgpu.BindGroup, fill u64, dim u32, mode u32, rounds slice Round, hidden Clip = {
  let s = batch.screen
  let x = batch.ox
  let y = batch.oy
  let gone = batch.fade
  let left, top, width, height = patchbounds k b s x y
  if width <= 0 || height <= 0 then return
  preparecopy g
  part g under.view
  let patch = target g (u32 width) (u32 height)
  let w = f32 width
  let h = f32 height
  begin g Screen { w, h, 1 } rounds[0..0]
  copypieces under.group (f32 left) (f32 top) w h (if s.scale == 1 && x == 0 && y == 0 then hidden else Clip { })
  part g patch.view
  beginat g s x y rounds
  batch.cleared = true
  fade gone
  let origin = u64 left | u64 top << 32
  var q = Instance { fill = origin, first = mode }
  var clip = k
  var pipe = wgpu.RenderPipeline { }
  if group.id == 0 then {
    q.kind = u32 BoxQuad | dim
    q.radii = b.radii
    q.border = fill
    if renderer.compositebox.id == 0 then renderer.compositebox = makepipeline g BLEND "compositeBox" true
    pipe = renderer.compositebox
  } else {
    q.kind = u32 ImageQuad | FLAG_ENCODED
    let native = s.scale == 1 && x == 0 && y == 0 && k.round == 0
    let aligned = b.w == src.w && b.h == src.h && b.x == f32 (int b.x) && b.y == f32 (int b.y)
    if outline.gpu.compact g && native && aligned then {
      clip = cut k (edges b 1) 1 0
      if renderer.compositepixel.id == 0 then renderer.compositepixel = makepipeline g BLEND "compositePixel" true
      pipe = renderer.compositepixel
    } else {
      q.stepx = src.w / b.w
      q.stepy = src.h / b.h
      q.limx1 = src.w
      q.limy1 = src.h
      if renderer.composite.id == 0 then renderer.composite = makepipeline g BLEND "composite" true
      pipe = renderer.composite
    }
  }
  if blendpieces clip b q group hidden pipe then submit g under.view patch.group
  release g patch
}

-- The pointwise blend samples one texel of the patch per destination
-- pixel. Leave a guard pixel when moving the occlusion into patch space.
fn copypieces group wgpu.BindGroup, left f32, top f32, w f32, h f32, hidden Clip = {
  let hole = Clip { hidden.x0 - left + 1, hidden.y0 - top + 1, hidden.x1 - left - 1, hidden.y1 - top - 1, 0 }
  let _ = blendpieces Clip { 0, 0, w, h, 0 } { w = w, h = h } { kind = u32 ImageQuad, srcx = left, srcy = top } group hole renderer.copypatch
}

fn blendpieces k Clip, b Box, q Instance, group wgpu.BindGroup, hidden Clip, pipe wgpu.RenderPipeline -> bool = {
  let parts = if hidden.x0 < hidden.x1 && hidden.y0 < hidden.y1 then 4 else 1
  for side in 0..parts {
    let piece = if parts == 1 then k else strip k hidden side
    if quad piece b q group then batch.pipes[batch.count - 1] = pipe
  }
  batch.count != 0
}

-- The backdrop's two stages. The WGSL is src/std/paint/backdrop.wgsl.
-- blur is a Gaussian along one axis of the texture it reads, a texel
-- for each pixel of its target: its numbers are the axis, 1 0 or 0 1,
-- the deviation in texels and how many texels it reaches each way, and
-- a texel's weight is the Gaussian's integral over that texel, so that
-- a deviation near nothing leaves the texture as it is. backdrop fills
-- a shape with the texture as it is between its texels' centres, by a
-- straight line each way, and the instance's color over that: its
-- numbers are the target's pixel at the corner of the texture's first
-- texel, x and y, and how many texels a pixel is. Both read inside the
-- instance's limit alone: a texel past it is the limit's nearest.
const BACKDROP str = blob "BQFnhzEezYkZJJSF2VhY3o4ZsnbrQgtNAiPVhV5gBgAC"

-- What a backdrop's picture is made on: two textures of w by h texels,
-- of which a picture has the first corner, and the stages' pipelines,
-- made with the first picture. The textures are as wide as the widest
-- picture since rest and as tall as the tallest, so that the backdrops
-- of one frame, and of the next, are made on the same two: they grow
-- and are never made smaller or anew for a picture of another shape,
-- and a picture that would grow them past SCRATCH is made coarser
-- (backdrop). The rest is the
-- picture being made (backdrop): a texel of it is step pixels of the
-- target a side, its first texel's corner is at lx, ly of that grid,
-- it is pw by ph texels, and a pass blurs it by dev texels, reaching
-- reach each way. It is the mean of a picture mid times as fine a
-- side, which is the mean of the target's pixels, or for a mid of 1 of
-- the target's pixels itself.
type Scratch = rec
  pair arr 2 Texture,
  w int,
  h int,
  blur wgpu.RenderPipeline,
  glass wgpu.RenderPipeline,
  step int,
  lx int,
  ly int,
  pw int,
  ph int,
  dev f32,
  reach int,
  mid int

global scratch Scratch

-- The turns a backdrop takes (backdrop).
const TURNS int = 6

-- The pixels a side a picture's first mean takes at most. A coarser
-- picture is the mean of that one: with one pass that read 256 pixels
-- for each of 4,000 texels, a pane cost the GPU three times what it
-- does with two that read 16 each (docs/measurements/ui-backdrop.md).
const MEAN int = 4

-- The coarsest picture a blur asks for: a texel for 16 pixels a side,
-- the most the shader's mean of an image takes whole.
const COARSEST int = 16

-- The texels of each of the two textures at most, 32 MiB. A picture
-- that would have them be more is made coarser: a pane over all of a
-- display of 2560 by 1600 at a texel a pixel is a little more, with
-- the blur's reach around it and the sides' rounding, and is made at
-- half that.
const SCRATCH int = 4194304

-- A side of the two textures is a multiple of this.
const SCRATCH_SIDE int = 64

-- The least deviation a blur's pass is given, in texels: under it the
-- pass leaves the texture as it is, to a binary32.
const FINEST f32 = 0.015625

fn side n int -> int = (n + SCRATCH_SIDE - 1) / SCRATCH_SIDE * SCRATCH_SIDE

-- Whether a picture of w by h texels fits the two textures, grown to
-- hold it beside the pictures they held since rest.
fn fits w int, h int -> bool = {
  let nw = if side w > scratch.w then side w else scratch.w
  let nh = if side h > scratch.h then side h else scratch.h
  nw * nh <= SCRATCH
}

-- The whole number that is v, not below zero, or the next above it.
fn up v f32 -> int = {
  let t = int v
  if f32 t < v then t + 1 else t
}

-- A box filled with what the frame has under it, seen through a
-- Gaussian of sigma units' deviation, with tint over it and the box's
-- border over that: TURNS turns, from 0, each of which stages what it
-- needs and says the view the caller is to draw the part onto (part)
-- before the next, or the zero view where there is nothing to draw
-- first. It sends nothing itself, so that it is no suspension point of
-- its caller's.
--
-- The frame is being painted onto under, a target (target) of the
-- frame's size. Turn 0 stages nothing: what is staged goes onto under,
-- so that the box reads everything drawn before it. Then a picture of
-- what is under the part of the box inside its clip, and as far around
-- it as the blur reaches, is made on the painter's two textures: the
-- mean of each step by step pixels of under, the texels on a grid that
-- stands on the target's first pixel, so that a box that moves is
-- blurred from the same texels, taken MEAN pixels a side at most
-- (turn 1) and for a coarser picture the mean of that (2); that
-- blurred along x (3), and that along y (4). Past the target's edge
-- its last pixels stand for what is not there. The last turn stages
-- the box, one draw of the frame like any other: its shape, clip, fade
-- and border are the painter's. Its fill is opaque under the tint: the
-- picture's colors with an alpha of 1, which is the picture over
-- black, as a display shows a frame, so that nothing of what is under
-- the box shows sharp where the frame has no alpha. The box is not
-- dimmed: of glass in a dimmed scene the caller gives the tint and the
-- border dimmed, and the picture was dimmed where it was drawn. The
-- picture is read when the part with that draw is drawn, which is
-- before the next backdrop's is made: turn 0 of the next has the
-- caller draw that part, and the textures grow, where a picture needs
-- them larger, in turn 1 and not before. A draw staged while they are
-- given back would read whatever is made next, whose id is theirs.
--
-- step is 1 for a deviation under 3 pixels and doubles with the
-- deviation from there, to COARSEST, so that a pass's deviation is 1.5
-- to 3 texels and reaches 11 at most, up to a deviation of 48 pixels;
-- past that the texels stay and the reach grows. A coarser picture's
-- passes are given what is left of the variance after the mean's and
-- the straight line's, a quarter of step squared. A picture that would
-- not fit the textures, grown to hold it and no more than SCRATCH
-- (fits), is made coarser still, and is then blurred no less than its
-- texels are wide; one whose first mean would not fit is the mean of
-- the target's pixels in one pass, of 16 samples a side past 16
-- pixels.
--
-- The passes onto the two textures are drawn with the frame's uniform
-- as it is: a quad is given in the frame's units where the vertex
-- stage, which divides by the frame's size, has it cover the texels
-- meant on a texture of another size, and its box where the fragment
-- stage, which reads the pixel it is at, has that be the picture's
-- rectangle.
fn backdrop g ref wgpu.Gpu, under Texture, k Clip, b Box, sigma f32, tint u64, turn int -> wgpu.TextureView = {
  let frame = batch.screen
  if turn == 0 then {
    let v = cut k (edges b frame.scale) frame.scale 0
    let x0 = low (high ((v.x0 - batch.ox) * frame.scale) 0) (frame.w - 1)
    let y0 = low (high ((v.y0 - batch.oy) * frame.scale) 0) (frame.h - 1)
    let x1 = high (low ((v.x1 - batch.ox) * frame.scale) frame.w) (x0 + 1)
    let y1 = high (low ((v.y1 - batch.oy) * frame.scale) frame.h) (y0 + 1)
    let px = sigma * frame.scale
    var step = 1
    while step < COARSEST && px >= 3 * f32 step { step = step * 2 }
    while true {
      let spread = float (px * px) - (if step == 1 then 0.0 else float (step * step) * 0.25)
      scratch.dev = f32 (math.sqrt spread) / f32 step
      if scratch.dev < FINEST then scratch.dev = FINEST
      scratch.reach = int (REACH * scratch.dev) + 1
      scratch.lx = int (x0 / f32 step) - scratch.reach - 2
      scratch.ly = int (y0 / f32 step) - scratch.reach - 2
      scratch.pw = up (x1 / f32 step) + scratch.reach + 2 - scratch.lx
      scratch.ph = up (y1 / f32 step) + scratch.reach + 2 - scratch.ly
      scratch.mid = if step > MEAN then step / MEAN else 1
      if !fits (scratch.pw * scratch.mid) (scratch.ph * scratch.mid) then scratch.mid = 1
      if fits scratch.pw scratch.ph then break
      step = step * 2
    }
    scratch.step = step
    if scratch.glass.id == 0 then for i in 0..2 {
      let made = pipeline g BACKDROP (if i == 0 then "blur" else "backdrop")
      if i == 0 then scratch.blur = made else scratch.glass = made
    }
    return under.view
  }
  if turn == TURNS - 1 then {
    let w = f32 scratch.pw
    let h = f32 scratch.ph
    let pipe = batch.pipeline
    let numbers = batch.numbers
    batch.pipeline = scratch.glass
    batch.numbers[0] = f32 (scratch.lx * scratch.step)
    batch.numbers[1] = f32 (scratch.ly * scratch.step)
    batch.numbers[2] = 1 / f32 scratch.step
    batch.numbers[3] = 0
    let _ = quad k b { radii = b.radii, fill = tint, border = b.border, borderw = b.borderw, limx1 = w, limy1 = h, kind = u32 BoxQuad } scratch.pair[0].group
    shade pipe numbers
    return wgpu.TextureView { }
  }
  let two = scratch.mid > 1
  if turn == 2 && !two then return wgpu.TextureView { }
  let fine = if turn == 1 then scratch.mid else 1
  let sw = side (scratch.pw * fine)
  let sh = side (scratch.ph * fine)
  if turn == 1 && (sw > scratch.w || sh > scratch.h) then {
    let nw = if sw > scratch.w then sw else scratch.w
    let nh = if sh > scratch.h then sh else scratch.h
    for i in 0..2 {
      if scratch.w != 0 then release g scratch.pair[i]
      scratch.pair[i] = target g (u32 nw) (u32 nh)
    }
    scratch.w = nw
    scratch.h = nh
  }
  let w = f32 (scratch.pw * fine)
  let h = f32 (scratch.ph * fine)
  var q = Instance { x0 = batch.ox, y0 = batch.oy, x1 = batch.ox + w * frame.w / (f32 scratch.w * frame.scale), y1 = batch.oy + h * frame.h / (f32 scratch.h * frame.scale), x = batch.ox * frame.scale, y = batch.oy * frame.scale, w = batch.ox * frame.scale + w, h = batch.oy * frame.scale + h, limx1 = w, limy1 = h, kind = u32 BoxQuad }
  if turn == 1 then {
    q.srcx = f32 (scratch.lx * scratch.step)
    q.srcy = f32 (scratch.ly * scratch.step)
    q.stepx = f32 (scratch.step / scratch.mid) * frame.scale
    q.limx1 = frame.w
    q.limy1 = frame.h
  } else if turn == 2 then {
    q.stepx = f32 scratch.mid * frame.scale
    q.limx1 = w * f32 scratch.mid
    q.limy1 = h * f32 scratch.mid
  } else {
    if turn == 3 then q.srcx = 1 else q.srcy = 1
    q.stepx = scratch.dev
    q.stepy = f32 scratch.reach
  }
  if turn < 3 then {
    q.stepy = q.stepx
    q.kind = u32 ImageQuad | FLAG_ENCODED
  }
  let to = if turn == 1 && two || turn == 3 then 1 else 0
  store batch.staged[0..STAGED] (batch.count * INSTANCE) q
  batch.groups[batch.count] = if turn == 1 then under.group else scratch.pair[1 - to].group
  batch.pipes[batch.count] = if turn < 3 then wgpu.RenderPipeline { } else scratch.blur
  batch.count = batch.count + 1
  batch.cleared = false
  scratch.pair[to].view
}

-- What the backdrops' pictures were made on, given back: for whoever
-- draws frames that have none any more.
fn rest g ref wgpu.Gpu = if scratch.w != 0 then {
  for i in 0..2 { release g scratch.pair[i] }
  scratch.w = 0
  scratch.h = 0
}

-- The least an outline's box may be across, in pixels, to be drawn: a
-- smaller one covers under a thousandth of any pixel, and the shader's
-- step across it leaves what a binary32 holds as the box nears nothing.
const SPECK f32 = 0.0009765625

-- A prepared outline at word first of the group's texture, over box from x, y, in ink. Its
-- quad reaches a pixel past the box, where an edge on the box's side
-- still covers part of a pixel.
fn contour k Clip, x f32, y f32, box outline.Bounds, ink u64, group wgpu.BindGroup, dim u32, first u32 = {
  if box.w * batch.screen.scale < SPECK || box.h * batch.screen.scale < SPECK then return
  let m = 1 / batch.screen.scale
  let b = clipto k (x + box.x - m) (y + box.y - m) (box.w + 2 * m) (box.h + 2 * m)
  if b.x0 >= b.x1 || b.y0 >= b.y1 then return
  let n = batch.numbers
  store batch.staged[0..STAGED] (batch.count * INSTANCE) Instance { x0 = b.x0, y0 = b.y0, x1 = b.x1, y1 = b.y1, x = x + box.x, y = y + box.y, w = box.w, h = box.h, fill = ink, fade = batch.fade, srcx = n[0], srcy = n[1], stepx = n[2], stepy = n[3], kind = u32 OutlineQuad | dim, round = u32 k.round, first = first }
  batch.groups[batch.count] = group
  batch.pipes[batch.count] = if batch.pipeline.id == 0 then renderer.contours else batch.pipeline
  batch.count = batch.count + 1
}

-- Whether the buffer has room for n more draws.
fn room n int -> bool = batch.count + n <= INSTANCES

-- The part staged drawn onto view: the instances, and a pass that loads
-- what the parts before it drew.
fn part g ref wgpu.Gpu, view wgpu.TextureView = submit g view { }

fn submit g ref wgpu.Gpu, view wgpu.TextureView, behind wgpu.BindGroup = {
  use wgpu.render_pass
  partnumber = partnumber + 1
  if batch.count != 0 then wgpu.queue.writebuffer g renderer.queue renderer.instances 0 batch.staged[0..batch.count * INSTANCE]
  let encoder = wgpu.device.createcommandencoder g renderer.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, (if batch.cleared then wgpu.LOAD_LOAD else wgpu.LOAD_CLEAR), wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g encoder attachments[0..1]
  render_pass.setvertexbuffer g pass 0 renderer.instances 0 wgpu.WHOLE_SIZE
  var with = u32 0
  var i = 0
  while i < batch.count {
    var groupid = batch.groups[i].id
    let pipe = if batch.pipes[i].id == 0 then renderer.pipeline.id else batch.pipes[i].id
    var j = i + 1
    while j < batch.count && batch.pipes[j].id == batch.pipes[i].id && (batch.groups[j].id == 0 || groupid == 0 || batch.groups[j].id == groupid) {
      if groupid == 0 then groupid = batch.groups[j].id
      j = j + 1
    }
    if pipe != with then render_pass.setpipeline g pass wgpu.RenderPipeline { pipe }
    with = pipe
    render_pass.setbindgroup g pass 0 (if groupid == 0 then blank.group else wgpu.BindGroup { groupid })
    if behind.id != 0 then render_pass.setbindgroup g pass 1 behind
    render_pass.draw g pass 6 (u32 (j - i)) 0 (u32 i)
    i = j
  }
  render_pass.end g pass
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g renderer.queue commands
  wgpu.command_buffer.release g commands
  render_pass.release g pass
  wgpu.command_encoder.release g encoder
  batch.cleared = true
  batch.count = 0
}

-- A placed glyph of a run, as std.paint.glyphs.run and
-- std.paint.emoji.draw read it: twelve bytes, the glyph's id, then its
-- baseline origin's x and y in 26.6 units (std.scene.Placement).
const PLACEMENT int = 12

-- A texture given back.
fn release g ref wgpu.Gpu, t Texture = {
  wgpu.bind_group.release g t.group
  wgpu.texture_view.release g t.view
  wgpu.texture.release g t.texture
}

-- The next pass to submit. An outline records the part that last used its rows.
global partnumber u64 = 1
