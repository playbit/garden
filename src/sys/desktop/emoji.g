-- Immutable font objects seen by the two scene snapshots. A departing
-- resource can still be drawn when the previous frame is captured.
type Font = rec
  name arr 32 byte,
  face std.text.color.Face,
  size int,
  serial int

-- The compositor owns the handles in its coroutine. Keep plain face metadata
-- once per cell, outside the frame storage reserved for every coroutine.
type Fonts = rec active arr 192 opt std.scene.host.Mapped, retired arr 192 opt std.scene.host.Mapped

global activefaces arr std.scene.host.RESOURCES Font
global retiredfaces arr std.scene.host.RESOURCES Font

fn sync fonts ref Fonts, peers ref std.scene.host.PeerCaps = {
  use std.scene.host
  for i in 0..host.RESOURCES {
    fonts.retired[i] = None
    let r = ref host.resources[i]
    let present = r.used && r.r.kind == u32 std.scene.ColorFontResource
    var reuse = false
    if let f = fonts.active[i] then {
      reuse = present && activefaces[i].serial == r.serial
      if reuse then fonts.active[i] = Some f else {
        retiredfaces[i] = activefaces[i]
        fonts.retired[i] = Some f
      }
    }
    if present && !reuse then {
      for k in 0..host.CLIENTS {
        if r.sent[k] then if let o = peers.res[i * host.CLIENTS + k] then {
          activefaces[i] = Font { r.r.hash, r.face, int r.r.size, r.serial }
          fonts.active[i] = Some o
          break
        }
      }
    }
  }
}

-- Default-instance COLRv1. Each completed upload owns one curve texture
-- and paint buffer. LRU age is shared across all faces and pixel sizes.
const BUDGET int = 8 * 1024 * 1024

type Entry = rec
  name arr 32 byte,
  id int,
  age int,
  bytes int,
  ink std.text.color.Clip,
  group std.wgpu.BindGroup,
  tex std.wgpu.Texture,
  view std.wgpu.TextureView,
  paints std.wgpu.Buffer

global glyphs arr 64 Entry
global age int
global resident int
global preparations int
global uploads int
global pipe std.wgpu.RenderPipeline
global painter std.wgpu.ComputePipeline
global pixels std.wgpu.Buffer
global capacity int
global writegroup std.wgpu.BindGroup
global readgroup std.wgpu.BindGroup
global layout std.wgpu.BindGroupLayout
global uniform std.wgpu.Buffer

fn evict g ref std.wgpu.Gpu, i int = {
  let e = ref glyphs[i]
  if e.bytes > 0 then {
    std.wgpu.bindgroup.release g e.group
    std.wgpu.buffer.release g e.paints
    std.wgpu.textureview.release g e.view
    std.wgpu.texture.release g e.tex
    resident = resident - e.bytes
  }
  e.age = 0
}

fn lookup name arr 32 byte, id int -> int = {
  for i in 0..glyphs.len {
    let e = ref glyphs[i]
    if e.age != 0 && e.id == id && std.scene.samename e.name name then return i
  }
  -1
}

fn cached g ref std.wgpu.Gpu, f ref Font, fontdata str, id int, clip std.text.color.Clip, ink std.text.color.Clip, slot int -> int = {
  use std.text.color std.wgpu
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
    print "desktop: unsupported COLRv1 glyph " id " in " (std.scene.host.hex16 f.name) "\n"
    return -1
  }
  let header = 4 * int (load u32 color.paints 0)
  e.ink = color.Clip { true, try decode color.Box color.paints[header + 4..header + 20] }
  let dev = gpu.scene.device
  let queue = gpu.scene.queue
  let extent = wgpu.Extent3D { 256, u32 rows, 1 }
  e.tex = wgpu.device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g queue wgpu.TexelCopyTextureInfo { texture = e.tex } color.words[0..rows * 1024] wgpu.TexelCopyBufferLayout { 0, 1024 } extent
  e.view = wgpu.texture.createview g e.tex
  e.paints = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { u64 (color.used * 4), wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
  wgpu.queue.writebuffer g queue e.paints 0 color.paints[0..color.used * 4]
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = e.view }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = e.paints, size = u64 (color.used * 4) }
  e.group = wgpu.device.createbindgroup g dev layout entries
  resident = resident + bytes
  uploads = uploads + 1
  i
}

fn setup g ref std.wgpu.Gpu = {
  use std.wgpu std.wgpu.device
  let dev = gpu.scene.device
  let kernel = std.text.colr.module g dev COMPUTE
  painter = device.createcomputepipeline g dev kernel "main"
  layout = wgpu.computepipeline.getbindgrouplayout g painter 0
  wgpu.shadermodule.release g kernel
  let module = device.createshadermodule g dev RESOLVE
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 wgpu.ColorTargetState
  targets[0] = wgpu.ColorTargetState { wgpu.FORMAT_RGBA16FLOAT, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  var buffers = buffer wgpu.VertexBufferLayout
  var attrs = buffer wgpu.VertexAttribute
  pipe = device.createrenderpipeline g dev wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..0] attrs[0..0] "fs" targets
  uniform = device.createbuffer g dev wgpu.BufferDescriptor { 64, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  wgpu.shadermodule.release g module
}

fn room g ref std.wgpu.Gpu, n int = {
  use std.wgpu
  if n <= capacity then return
  let dev = gpu.scene.device
  if capacity != 0 then {
    wgpu.bindgroup.release g readgroup
    wgpu.bindgroup.release g writegroup
    wgpu.buffer.release g pixels
  }
  capacity = (n + 4095) / 4096 * 4096
  pixels = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { u64 capacity, wgpu.BUFFER_STORAGE }
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 64 }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = pixels, size = u64 capacity }
  let a = wgpu.computepipeline.getbindgrouplayout g painter 1
  let b = wgpu.renderpipeline.getbindgrouplayout g pipe 0
  writegroup = wgpu.device.createbindgroup g dev a entries
  readgroup = wgpu.device.createbindgroup g dev b entries
  wgpu.bindgrouplayout.release g a
  wgpu.bindgrouplayout.release g b
}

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
  slot u32,
  dim u32,
  left u32,
  top u32,
  w u32,
  h u32

fn draw g ref std.wgpu.Gpu, fonts ref Fonts, r ref std.scene.host.Placed, dim u32, target std.wgpu.TextureView = {
  let i = r.resource
  if let file = fonts.active[i] then {
    let f = ref activefaces[i]
    let matches = std.scene.samename f.name r.tree.node.resource
    if matches then drawrun g f file.bytes[0..f.size] r dim target
    fonts.active[i] = Some file
    if matches then return
  }
  if let file = fonts.retired[i] then {
    let f = ref retiredfaces[i]
    if std.scene.samename f.name r.tree.node.resource then drawrun g f file.bytes[0..f.size] r dim target
    fonts.retired[i] = Some file
  }
}

-- Bound scratch even when a transformed glyph spans the entire display.
fn drawrun g ref std.wgpu.Gpu, font ref Font, fontdata str, r ref std.scene.host.Placed, dim u32, target std.wgpu.TextureView = {
  use std.scene
  let node = ref r.tree.node
  let clip = std.canvas.clipto r.clip r.x r.y (int node.w) (int node.h)
  if clip.x0 >= clip.x1 || clip.y0 >= clip.y1 then return
  if pipe.id == 0 then setup g
  if gpu.batch.count != 0 || !gpu.batch.cleared then std.canvas.part g gpu.scene.renderer gpu.batch gpu.scene.cursor.group target
  let screen = gpu.scene.renderer.written
  let d = f32 screen.halves * 0.5
  let em = d * f32 node.srcw
  let units = f32 font.face.tt.units
  let scale = em / units
  let colr = font.face.colr
  var u = Draw { x0 = d * f32 clip.x0, y0 = d * f32 clip.y0, x1 = d * f32 clip.x1, y1 = d * f32 clip.y1, pixel = units / em, width = f32 screen.w, height = f32 screen.h, alpha = u32 (scene.host.clampalpha node.color >> 48), dim = dim }
  for j in 0..int node.textsize / scene.PLACEMENT {
    use std.text.color std.outline
    let pos = j * scene.PLACEMENT
    let p = try decode scene.Placement r.tree.text[pos..pos + scene.PLACEMENT]
    u.x = f32 (r.x * 64 + int p.x) * (d / 64.0)
    u.y = f32 (r.y * 64 + int p.y) * (d / 64.0)
    let found = lookup font.name (int p.id)
    var clipbox = color.Clip { }
    var ink = color.Clip { }
    if found >= 0 then ink = glyphs[found].ink else {
      clipbox = color.bounds fontdata[colr.off..colr.off + colr.len] font.face (int p.id)
      ink = clipbox
      if !ink.explicit then if let b = color.paint.envelope fontdata font.face (int p.id) then ink = color.Clip { true, b }
    }
    if ink.explicit then {
      let b = ink.box
      if b.left >= b.right || b.bottom >= b.top then continue
      if u.x + b.right * scale + 1 <= u.x0 || u.x + b.left * scale - 1 >= u.x1 || u.y - b.bottom * scale + 1 <= u.y0 || u.y - b.top * scale - 1 >= u.y1 then continue
    }
    let slot = cached g font fontdata (int p.id) clipbox ink found
    if slot < 0 then continue
    let b = glyphs[slot].ink.box
    let left = outline.high u.x0 (u.x + b.left * scale - 1.0)
    let top = outline.high u.y0 (u.y - b.top * scale - 1.0)
    let right = outline.low u.x1 (u.x + b.right * scale + 1.0)
    let bottom = outline.low u.y1 (u.y - b.bottom * scale + 1.0)
    if right <= left || bottom <= top then continue
    u.left = u32 (trunc (float left))
    u.top = u32 (trunc (float top))
    u.w = u32 (trunc (float right)) + 1 - u.left
    u.h = u32 (trunc (float bottom)) + 1 - u.top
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

fn tile g ref std.wgpu.Gpu, u Draw, glyph std.wgpu.BindGroup, target std.wgpu.TextureView = {
  use std.wgpu std.wgpu.computepass std.wgpu.renderpass
  room g (int u.w * int u.h * 16)
  wgpu.queue.writebuffer g gpu.scene.queue uniform 0 (encode u)
  let enc = wgpu.device.createcommandencoder g gpu.scene.device
  let compute = wgpu.commandencoder.begincomputepass g enc
  computepass.setpipeline g compute painter
  computepass.setbindgroup g compute 0 glyph
  computepass.setbindgroup g compute 1 writegroup
  computepass.dispatchworkgroups g compute ((u.w + 7) / 8) ((u.h + 7) / 8) 1
  computepass.end g compute
  var targets = arr 1 wgpu.RenderPassColorAttachment
  targets[0] = wgpu.RenderPassColorAttachment { view = target, loadop = wgpu.LOAD_LOAD, storeop = wgpu.STORE_STORE }
  let pass = wgpu.commandencoder.beginrenderpass g enc targets
  renderpass.setpipeline g pass pipe
  renderpass.setbindgroup g pass 0 readgroup
  renderpass.draw g pass 6 1 0 0
  renderpass.end g pass
  let cmd = wgpu.commandencoder.finish g enc
  wgpu.queue.submit g gpu.scene.queue cmd
  wgpu.commandbuffer.release g cmd
  renderpass.release g pass
  computepass.release g compute
  wgpu.commandencoder.release g enc
}

const COMPUTE str = "struct Draw { clip: vec4f, origin: vec2f, pixel: f32, alpha: u32, screen: vec2f, slot: u32, dim: u32, tile: vec4u };\n@group(1) @binding(0) var<uniform> u: Draw;\n@group(1) @binding(1) var<storage,read_write> pixels: array<vec4f>;\n@compute @workgroup_size(8,8) fn main(@builtin(global_invocation_id) id: vec3u) {\n    if any(id.xy >= u.tile.zw) { return; }\n    let p = vec2f(u.tile.xy+id.xy)+.5;\n    let c = paint(data[u.slot],(p-u.origin)*vec2f(u.pixel,-u.pixel),u.pixel)*unpack2x16float(u.alpha).x;\n    let p3 = mat3x3f(vec3f(.8225929,.0331995,.0170853),vec3f(.177534,.9667835,.0723957),vec3f(0.,0.,.9103015))*c.rgb;\n    let rgb = select(p3,vec3f(dot(p3,vec3f(.22897456,.69173852,.07928691))*.5),u.dim!=0u);\n    pixels[id.x+id.y*u.tile.z] = vec4f(rgb,c.a);\n}\n"
const RESOLVE str = "struct Draw { clip: vec4f, origin: vec2f, pixel: f32, alpha: u32, screen: vec2f, slot: u32, dim: u32, tile: vec4u };\n@group(0) @binding(0) var<uniform> u: Draw;\n@group(0) @binding(1) var<storage,read> pixels: array<vec4f>;\n@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {\n    let a = max(u.clip.xy,vec2f(u.tile.xy));\n    let b = min(u.clip.zw,vec2f(u.tile.xy+u.tile.zw));\n    let p = vec2f(select(a.x,b.x,i==1u||i==4u||i==5u),select(a.y,b.y,i==2u||i==3u||i==5u));\n    return vec4f((p/u.screen*2.-1.)*vec2f(1.,-1.),0.,1.);\n}\n@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {\n    let xy = vec2u(p.xy)-u.tile.xy;\n    return pixels[xy.x+xy.y*u.tile.z];\n}\n"
