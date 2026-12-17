-- std.paint.emoji: runs of a colour font, COLRv1, each glyph painted by
-- a compute pass into a tile and resolved onto the target.

-- A colour font a run may name: its name, the SHA-256 of its bytes, its
-- face and its bytes' length. serial tells it from another that had its
-- place before.
type Font = rec
  name arr 32 byte,
  face text.color.Face,
  size int,
  serial int

-- The colour fonts the cell's draws may name, by a number below FONTS:
-- the bytes of each, kept mapped, as it is now (active) and as it was
-- while a frame drawn before may still be drawn again (retired). The
-- handles are their owner's coroutine's, so the owner keeps this and
-- hands it to draw. The faces are the cell's, once.
const FONTS int = 192

type Fonts = rec active arr 192 opt Mapped, retired arr 192 opt Mapped

global stock Font
global activefaces arr FONTS Font
global retiredfaces arr FONTS Font

-- Default-instance COLRv1. Each completed upload owns one curve texture
-- and paint buffer. LRU age is shared across all faces and pixel sizes.
const BUDGET int = 8 * 1024 * 1024

type Entry = rec
  name arr 32 byte,
  id int,
  age int,
  bytes int,
  ink text.color.Clip,
  group wgpu.BindGroup,
  tex wgpu.Texture,
  view wgpu.TextureView,
  paints wgpu.Buffer

global glyphs arr 64 Entry
global age int
global resident int
global preparations int
global uploads int
global pipe wgpu.RenderPipeline
global painter wgpu.ComputePipeline
global pixels wgpu.Buffer
global capacity int
global writegroup wgpu.BindGroup
global readgroup wgpu.BindGroup
global layout wgpu.BindGroupLayout
global uniform wgpu.Buffer

fn evict g ref wgpu.Gpu, i int = {
  let e = ref glyphs[i]
  if e.bytes > 0 then {
    wgpu.bind_group.release g e.group
    wgpu.buffer.release g e.paints
    wgpu.texture_view.release g e.view
    wgpu.texture.release g e.tex
    resident = resident - e.bytes
  }
  e.age = 0
}

fn lookup name arr 32 byte, id int -> int = {
  for i in 0..glyphs.len {
    let e = ref glyphs[i]
    if e.age != 0 && e.id == id && samename e.name name then return i
  }
  -1
}

fn cached g ref wgpu.Gpu, f ref Font, fontdata str, id int, clip text.color.Clip, ink text.color.Clip, slot int -> int = {
  use text.color wgpu.device
  age = age + 1
  if slot >= 0 then {
    glyphs[slot].age = age
    return if glyphs[slot].bytes > 0 then slot else -1
  }
  preparations = preparations + 1
  let valid = color.paint.compile fontdata f.face id clip
  let rows = if color.end == 0 then 1 else (color.end + 255) / 256
  let bytes = if valid then rows * 1024 + color.used * 4 else 0
  var i = 0
  loop {
    for j in 0..glyphs.len { if glyphs[j].age < glyphs[i].age then i = j }
    if glyphs[i].age == 0 && resident + bytes <= BUDGET then break
    if glyphs[i].age == 0 then {
      for j in 0..glyphs.len {
        if glyphs[j].age > 0 && (glyphs[i].age == 0 || glyphs[j].age < glyphs[i].age) then i = j
      }
    }
    evict g i
  }
  let e = ref glyphs[i]
  e = Entry { name = f.name, id = id, age = age, bytes = bytes, ink = ink }
  if !valid then {
    print "paint: unsupported COLRv1 glyph " id " in " (hex16 f.name) "\n"
    return -1
  }
  let header = 4 * int (load u32 color.paints 0)
  e.ink = color.Clip { true, try decode color.Box color.paints[header + 4..header + 20] }
  let dev = renderer.device
  let queue = renderer.queue
  let extent = wgpu.Extent3D { 256, u32 rows, 1 }
  e.tex = device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g queue { texture = e.tex } color.words[0..rows * 1024] wgpu.TexelCopyBufferLayout { 0, 1024 } extent
  e.view = wgpu.texture.createview g e.tex
  e.paints = device.createbuffer g dev wgpu.BufferDescriptor { u64 (color.used * 4), wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
  wgpu.queue.writebuffer g queue e.paints 0 color.paints[0..color.used * 4]
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = e.view }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = e.paints, size = u64 (color.used * 4) }
  e.group = device.createbindgroup g dev layout entries
  resident = resident + bytes
  uploads = uploads + 1
  i
}

fn setup g ref wgpu.Gpu = {
  use wgpu.device
  let dev = renderer.device
  let kernel = outline.gpu.module g dev COMPUTE
  painter = device.createcomputepipeline g dev kernel "main"
  layout = wgpu.compute_pipeline.getbindgrouplayout g painter 0
  wgpu.shader_module.release g kernel
  let module = device.createshadermodule g dev RESOLVE
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 wgpu.ColorTargetState
  targets[0] = wgpu.ColorTargetState { wgpu.FORMAT_RGBA16FLOAT, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  var buffers = buffer wgpu.VertexBufferLayout
  var attrs = buffer wgpu.VertexAttribute
  pipe = device.createrenderpipeline g dev { vertex = module, fragment = module } "vs" buffers[0..0] attrs[0..0] "fs" targets
  uniform = device.createbuffer g dev wgpu.BufferDescriptor { 64, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  wgpu.shader_module.release g module
}

fn room g ref wgpu.Gpu, n int = {
  if n <= capacity then return
  let dev = renderer.device
  if capacity != 0 then {
    wgpu.bind_group.release g readgroup
    wgpu.bind_group.release g writegroup
    wgpu.buffer.release g pixels
  }
  capacity = (n + 4095) / 4096 * 4096
  pixels = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { u64 capacity, wgpu.BUFFER_STORAGE }
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 64 }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = pixels, size = u64 capacity }
  let a = wgpu.compute_pipeline.getbindgrouplayout g painter 1
  let b = wgpu.render_pipeline.getbindgrouplayout g pipe 0
  writegroup = wgpu.device.createbindgroup g dev a entries
  readgroup = wgpu.device.createbindgroup g dev b entries
  wgpu.bind_group_layout.release g a
  wgpu.bind_group_layout.release g b
}

-- Align the tile rectangle to 16 bytes.
type Draw = rec
  x0 f32,
  y0 f32,
  x1 f32,
  y1 f32,
  x f32,
  y f32,
  pixel f32,
  alpha u32,
  width f32,
  height f32,
  dim u32,
  pad u32,
  left u32,
  top u32,
  w u32,
  h u32

-- A run of colour font number i, which must be the one named name: each
-- of placements at its baseline origin in 26.6 units from x, y, at em
-- units to the em, its alpha color's, cut to k.
fn draw g ref wgpu.Gpu, fonts ref Fonts, i int, name arr 32 byte, k Clip, x float, y float, em f32, color u64, placements str, dim u32, target wgpu.TextureView = {
  run g (Some fonts) i name k x y em color dim target { placements }
}

-- A stock run has no sender. Borrow the placements after taking any sender's
-- mapping, and release both borrows before restoring it to its generation.
fn run g ref wgpu.Gpu, fonts opt ref Fonts, i int, name arr 32 byte, k Clip, x float, y float, em f32, color u64, dim u32, target wgpu.TextureView, placements (fn -> str) = {
  for age in 0..2 {
    var f = if i < 0 then stock else if age == 0 then activefaces[i] else retiredfaces[i]
    if i >= 0 && !samename f.name name then continue
    let mapped = if fonts then if age == 0 then fonts.active[i] else fonts.retired[i] else None
    let present = if mapped then true else i < 0
    if !present then continue
    {
      let data = if mapped then mapped.bytes[0..f.size] else text.noto.FONT
      if data.len == 0 then return
      if f.size == 0 then {
        let face = try text.color.open data
        f = Font { name = name, face = face, size = data.len }
        stock = f
      }
      drawrun g (ref f) data k x y em (u32 (color >> 48)) (placements ()) dim target
    }
    if fonts then { if age == 0 then fonts.active[i] = mapped else fonts.retired[i] = mapped }
    return
  }
}

fn samename a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

-- Bound scratch even when a transformed glyph spans the entire display.
fn drawrun g ref wgpu.Gpu, font ref Font, fontdata str, clip Clip, x float, y float, size f32, alpha u32, placements str, dim u32, target wgpu.TextureView = {
  if clip.x0 >= clip.x1 || clip.y0 >= clip.y1 then return
  if pipe.id == 0 then setup g
  if batch.count != 0 || !batch.cleared then part g target
  let screen = batch.screen
  let d = screen.scale
  let em = d * size
  let units = f32 font.face.tt.units
  let scale = em / units
  let colr = font.face.colr
  var u = Draw { x0 = d * (clip.x0 - batch.ox), y0 = d * (clip.y0 - batch.oy), x1 = d * (clip.x1 - batch.ox), y1 = d * (clip.y1 - batch.oy), pixel = units / em, width = screen.w, height = screen.h, alpha = alpha, dim = dim }
  for j in 0..placements.len / PLACEMENT {
    use text.color
    let pos = j * PLACEMENT
    let id = int (load u32 placements pos)
    u.x = f32 ((x - float batch.ox + float (load i32 placements (pos + 4)) / 64.0) * float d)
    u.y = f32 ((y - float batch.oy + float (load i32 placements (pos + 8)) / 64.0) * float d)
    let found = lookup font.name id
    var clipbox = color.Clip { }
    var ink = color.Clip { }
    if found >= 0 then ink = glyphs[found].ink else {
      clipbox = color.bounds fontdata[colr.off..colr.off + colr.len] font.face id
      ink = clipbox
      if !ink.explicit then if let b = color.paint.envelope fontdata font.face id then ink = color.Clip { true, b }
    }
    if ink.explicit then {
      let b = ink.box
      if b.left >= b.right || b.bottom >= b.top then continue
      if u.x + b.right * scale + 1 <= u.x0 || u.x + b.left * scale - 1 >= u.x1 || u.y - b.bottom * scale + 1 <= u.y0 || u.y - b.top * scale - 1 >= u.y1 then continue
    }
    let slot = cached g font fontdata id clipbox ink found
    if slot < 0 then continue
    let b = glyphs[slot].ink.box
    let left = outline.high u.x0 (u.x + b.left * scale - 1.0)
    let top = outline.high u.y0 (u.y - b.top * scale - 1.0)
    let right = outline.low u.x1 (u.x + b.right * scale + 1.0)
    let bottom = outline.low u.y1 (u.y - b.bottom * scale + 1.0)
    if right <= left || bottom <= top then continue
    u.left = u32 left
    u.top = u32 top
    u.w = u32 right + 1 - u.left
    u.h = u32 bottom + 1 - u.top
    let rightedge = u.left + u.w
    let bottomedge = u.top + u.h
    let origin = u.left
    while u.top < bottomedge {
      u.h = if bottomedge - u.top < 256 then bottomedge - u.top else 256
      u.left = origin
      while u.left < rightedge {
        u.w = if rightedge - u.left < 256 then rightedge - u.left else 256
        tile g u glyphs[slot].group target
        u.left = u.left + u.w
      }
      u.top = u.top + u.h
    }
  }
}

fn tile g ref wgpu.Gpu, u Draw, glyph wgpu.BindGroup, target wgpu.TextureView = {
  use wgpu.compute_pass wgpu.render_pass
  room g (int u.w * int u.h * 16)
  wgpu.queue.writebuffer g renderer.queue uniform 0 (encode u)
  let enc = wgpu.device.createcommandencoder g renderer.device
  let compute = wgpu.command_encoder.begincomputepass g enc
  compute_pass.setpipeline g compute painter
  compute_pass.setbindgroup g compute 0 glyph
  compute_pass.setbindgroup g compute 1 writegroup
  compute_pass.dispatchworkgroups g compute ((u.w + 7) / 8) ((u.h + 7) / 8) 1
  compute_pass.end g compute
  var targets = arr 1 wgpu.RenderPassColorAttachment
  targets[0] = wgpu.RenderPassColorAttachment { view = target, loadop = wgpu.LOAD_LOAD, storeop = wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g enc targets
  render_pass.setpipeline g pass pipe
  render_pass.setbindgroup g pass 0 readgroup
  render_pass.draw g pass 6 1 0 0
  render_pass.end g pass
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g renderer.queue cmd
  wgpu.command_buffer.release g cmd
  render_pass.release g pass
  compute_pass.release g compute
  wgpu.command_encoder.release g enc
}

-- The WGSL is src/std/paint/emoji-compute.wgsl.
const COMPUTE str = blob "79zHFX8dbQ2VugAE5CNyvQrvFinBjAE4f1ASc8ZjzPEd"

-- The WGSL is src/std/paint/emoji-resolve.wgsl.
const RESOLVE str = blob "HJMZ1NiEMHPtYJkvRuhRnuzji3zM4beeD8vMPumSBXr1"

-- The first eight bytes of a font's name in hexadecimal, as a scene's
-- host says a resource's.
fn hex16 h arr 32 byte -> arr 16 byte = {
  let digits = "0123456789abcdef"
  var s = arr 16 byte
  for i in 0..8 {
    s[2 * i] = digits[int (h[i] >> 4)]
    s[2 * i + 1] = digits[int (h[i] & 0xF)]
  }
  s
}
