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
-- many pixels a unit of the scene is, and the frame's rounded clips. An
-- instance is rect, the quad on the target in units, x0, y0, x1, y1,
-- already cut to its clip; box, the shape's own x, y, w, h; its
-- corners' radii, from the top left clockwise; colors, the straight
-- RGBA16Float fill and border; params, the border's width and a
-- shadow's blur; source, the texel at the box's origin and how many
-- texels a unit steps, or, of a box or an outline another pipeline
-- draws, that pipeline's four numbers (shade); limit, the part of the
-- texture the box may read, x0, y0, x1, y1; and kind, which is the draw
-- (box, image, glyph or outline) with the DIM bit, then the rounded
-- clip the draw is inside, 0 for none. Everything is in units but the
-- texels: the fragment stage multiplies by the scale and finds how
-- much of each pixel a shape covers.
--
-- The fragment stage fs is shaded of the instance's fill, ink: shaded
-- is the pixel of a shape filled with a premultiplied color, which a
-- stage of another pipeline (pipeline) finds for itself.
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
const SHADER str = blob "GCGaPhZfVQsQBLkRv3sQRkYzR7GzsXEFqRkETBDUSEvP"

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
  pipeline wgpu.RenderPipeline,
  layout wgpu.BindGroupLayout,
  plan wgpu.PipelineLayout,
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

-- The painter made on the cell's device, for targets of format. Its
-- layout is written out, the uniform and a texture a shader loads, and
-- is no pipeline's own: a bind group made with it serves every
-- pipeline of the painter's (pipeline).
fn start g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, format u32 = {
  var entries = arr 2 wgpu.BindGroupLayoutEntry
  entries[0] = wgpu.BindGroupLayoutEntry { 0, wgpu.STAGE_VERTEX + wgpu.STAGE_FRAGMENT, wgpu.BINDING_UNIFORM, 0 }
  entries[1] = wgpu.BindGroupLayoutEntry { 1, wgpu.STAGE_FRAGMENT, 0, wgpu.SAMPLE_FLOAT }
  var layouts = arr 1 wgpu.BindGroupLayout
  layouts[0] = wgpu.device.createbindgrouplayout g device entries[0..2]
  let screen = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 UNIFORM, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  renderer = Renderer { format = format, device = device, queue = queue, layout = layouts[0], plan = wgpu.device.createpipelinelayout g device layouts[0..1], screen = screen, instances = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 STAGED, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST } }
  renderer.pipeline = pipeline g "" "fs"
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
fn pipeline g ref wgpu.Gpu, more str, entry str -> wgpu.RenderPipeline = {
  var code = buffer byte
  for c in SHADER { push code c }
  for c in more { push code c }
  let module = outline.gpu.module g renderer.device code[0..code.len]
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
  targets[0] = wgpu.ColorTargetState { renderer.format, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  let made = wgpu.device.createrenderpipeline g renderer.device wgpu.RenderPipelineDescriptor { layout = renderer.plan, vertex = module, fragment = module } "vs" buffers[0..1] attributes[0..8] entry targets[0..1]
  wgpu.shadermodule.release g module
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
-- instance's source: the zero pipeline, the painter's own, for which
-- the numbers are nothing. An image and a glyph of a fixed-cell face
-- read their source for themselves and are the painter's own always.
fn shade p wgpu.RenderPipeline, numbers arr 4 f32 = {
  batch.pipeline = p
  for i in 0..4 { batch.numbers[i] = if p.id == 0 then 0 else numbers[i] }
}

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
  let shaded = batch.pipeline.id != 0 && v.kind & 3 == u32 BoxQuad
  if shaded then {
    v.srcx = batch.numbers[0]
    v.srcy = batch.numbers[1]
    v.stepx = batch.numbers[2]
    v.stepy = batch.numbers[3]
  }
  store batch.staged[0..STAGED] (batch.count * INSTANCE) v
  batch.groups[batch.count] = group
  batch.pipes[batch.count] = if shaded then batch.pipeline else wgpu.RenderPipeline { }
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
  let n = batch.numbers
  store batch.staged[0..STAGED] (batch.count * INSTANCE) Instance { x0 = b.x0, y0 = b.y0, x1 = b.x1, y1 = b.y1, x = x + box.x, y = y + box.y, w = box.w, h = box.h, fill = ink, fade = batch.fade, srcx = n[0], srcy = n[1], stepx = n[2], stepy = n[3], kind = u32 OutlineQuad | dim, round = u32 k.round }
  batch.groups[batch.count] = group
  batch.pipes[batch.count] = batch.pipeline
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
  renderpass.setvertexbuffer g pass 0 renderer.instances 0 wgpu.WHOLE_SIZE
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
    if pipe != with then renderpass.setpipeline g pass wgpu.RenderPipeline { pipe }
    with = pipe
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
