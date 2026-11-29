-- sys.desktop.gpu: the compositor's renderer on the GPU (docs/m7.md
-- 7), through wgpu. One pipeline draws everything: a rect, an image, a
-- glyph of a text and the cursor are each a quad, an instance of 64 bytes
-- in one vertex buffer, back to front in the order of the tree's walk,
-- blended over what is there as a color already multiplied by its alpha
-- is. The walk clips each quad to its clip as it writes it, so a clip
-- never ends a draw: the draws of a frame are split only where the
-- texture changes.
--
-- The shader integrates texels over each pixel's footprint with integer
-- coverage weights. SDR textures use the Display P3 transfer curve and
-- are linearized by the texture load. HDR texels and scene colors are
-- already linear P3. Premultiply each sample before the weighted sum,
-- then blend into a half-float target so negative RGB and EDR survive.
--
-- A resource becomes a texture once for each client that sent it, from
-- that client's own object, before the first frame after its hash was
-- checked (sync), and the texture goes with the client or the resource.
-- A client's nodes read its own texture: what a client writes into its
-- object after the hash was checked changes no other client's tile, and
-- its own not at all, the texture having the bytes as they were. The
-- instances of a frame go to the buffer INSTANCES at a time, each such
-- part a submit of its own, so that a frame of any size is drawn from a
-- buffer of one size: the walk stops where the buffer has no room for
-- the next node and goes on from there after the part is drawn (fill).
-- So only frame sends anything while a frame is drawn, the uniform when
-- the target is another and its one call of part, and the walk and what
-- it calls are plain functions.
--
-- With a window the target is the window's surface (docs/m7.md 6),
-- configured at the size the window has in the screen's pixels, whatever
-- that becomes (fit). A unit of the scene is the display's scale in
-- pixels each way, 0.5 to 4 by halves (sys.desktop, halves), which
-- starts as the screen's pixels to a point, so that the picture is the
-- size the Mac's own programs have theirs: the vertex stage multiplies
-- and the fragment stage finds where a pixel is in a node by dividing.
-- Without a surface the target is a linear P3 texture of the Display's
-- size. A final pass converts it to the Display's SDR frame buffer.
-- The inspector reads the linear texture at one pixel per scene unit.
-- Other scales and the window's surface use a separate texture for the
-- picture (cell/scene.h, "The picture").
--
-- An error of the device's is this renderer's own, since it sends
-- nothing a client chose but numbers it has checked: it is printed, and
-- ends the compositor, as the device's loss does.

-- Only the memory Display needs this conversion, after the whole scene is blended.
const SDR_SHADER str = "@group(0) @binding(0) var scene: texture_2d<f32>;\n@vertex\nfn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {\n    return vec4f(f32(i32((i & 1u) * 4u) - 1), f32(i32((i >> 1u) * 4u) - 1), 0.0, 1.0);\n}\n@fragment\nfn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {\n    let p3 = textureLoad(scene, vec2i(p.xy), 0).rgb;\n    let srgb = mat3x3f(vec3f(1.22494018, -0.04205695, -0.01963755),\n                       vec3f(-0.22494018, 1.04205695, -0.07863605),\n                       vec3f(0.0, 0.0, 1.09827360)) * p3;\n    let c = clamp(srgb, vec3f(0.0), vec3f(1.0));\n    let encoded = select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3f(0.0031308));\n    return vec4f(encoded, 1.0);\n}\n"

-- A texture the shader reads, and the bind group that has it beside the
-- uniform; serial and gen say which resource it was made of and which
-- client's object of it.
type Image = rec
  made bool,
  serial int,
  gen int,
  image std.canvas.Texture

-- What a frame is drawn with, made once: ids, which name the objects on
-- the wire, and no handles. width, height and scale are what the
-- window's surface, onsurface, was last fitted to (fit).
type Scene = rec
  onsurface bool,
  fitted bool,
  width u32,
  height u32,
  scale u32,
  surface std.wgpu.Surface,
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  renderer std.canvas.Renderer,
  cursor std.canvas.Texture

global scene Scene = Scene { }

-- A target of the renderer's own and the buffer it is read back
-- through, made at its first use and anew at another size (maketarget):
-- w by h pixels, pitch the bytes of a row read back. DisplayTarget's is the
-- Display's size, without a window, which a frame is drawn into at the
-- display's scale; PictureTarget's the display's size in units, a pixel a
-- unit, for the tree object's picture (sys.desktop, takepicture).
-- frame draws onto one of them or onto SurfaceTarget, the window's.
type Target = rec
  w u32,
  h u32,
  pitch u32,
  texture std.wgpu.Texture,
  view std.wgpu.TextureView,
  readback std.wgpu.Buffer

global targets arr 2 Target = arr 2 Target

type TargetKind = enum u32 DisplayTarget#0 | PictureTarget#1 | SurfaceTarget#2

-- The resources' textures, one for each client that sent the resource,
-- at resource * CLIENTS + slot, as the compositor holds their objects.
global images arr 1344 Image = arr 1344 Image

-- An outstanding visible snapshot can still be captured after the next
-- submission. Retire a replaced texture when both snapshots have passed it.
global retired arr 1344 Image

type Bindings = arr 1344 std.wgpu.BindGroup

global groups arr 2 Bindings
global batch std.canvas.Batch

-- The device, the pipeline, the buffers, the cursor's texture and the
-- target: the window's surface when there is one, s, which fit
-- configures, else a texture of the Display's size and the buffer it is
-- read back through.
fn start g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  let adapter = try std.wgpu.requestadapter g
  let device = try std.wgpu.adapter.requestdevice g adapter
  let queue = std.wgpu.device.getqueue g device
  scene = Scene { device = device, queue = queue, renderer = std.canvas.start g device queue std.wgpu.FORMAT_RGBA16FLOAT }
  if let surface = s then {
    scene.onsurface = true
    scene.surface = surface
  } else {
    maketarget g DisplayTarget (u32 displayw) (u32 displayh)
    startdisplay g
  }
  var arrow = arr 836 byte
  let shape = CURSOR
  for i in 0..209 {
    if shape[i] != 32 then {
      let v = if shape[i] == 35 then byte 0 else byte 255
      arrow[4 * i] = v
      arrow[4 * i + 1] = v
      arrow[4 * i + 2] = v
      arrow[4 * i + 3] = 255
    }
  }
  scene.cursor = std.canvas.picture g scene.renderer 11 19 std.wgpu.FORMAT_RGBA8UNORM_SRGB arrow[0..836]
}

-- The surface fitted to the window: its size in pixels and the screen's
-- pixels to a point as vzrun last said them (g.window), the surface
-- configured anew at that size when it is another, as after a window was
-- resized or moved to another screen. Nothing without a surface, whose
-- target start made, and nothing while the display sleeps: a size said
-- then is the wake's (cell/gpu.h). True when the surface was fitted: the
-- scene's size in units is then width and height divided by scale.
fn fit g ref std.wgpu.Gpu -> bool = {
  if !scene.onsurface || g.window.asleep then return false
  let w = g.window.width
  let h = g.window.height
  let scale = g.window.scale
  if scene.fitted && w == scene.width && h == scene.height && scale == scene.scale then return false
  std.wgpu.surface.configure g scene.surface std.wgpu.SurfaceConfiguration { scene.device, std.wgpu.EdrLinearP3, std.wgpu.TEXTURE_RENDER_ATTACHMENT, w, h, std.wgpu.ALPHA_OPAQUE, std.wgpu.PRESENT_FIFO }
  scene.fitted = true
  scene.width = w
  scene.height = h
  scene.scale = scale
  true
}

-- The renderer's own target, w by h pixels, and the buffer it is read
-- back through, rows of pitch bytes, the multiple of 256 a copy of a
-- texture to a buffer wants: made when there is none of that size, the
-- ones before released.
fn maketarget g ref std.wgpu.Gpu, kind TargetKind, w u32, h u32 = {
  let t = int (u32 kind)
  if targets[t].w == w && targets[t].h == h then return
  if targets[t].w != 0 then {
    std.wgpu.buffer.release g targets[t].readback
    std.wgpu.textureview.release g targets[t].view
    std.wgpu.texture.release g targets[t].texture
  }
  let pitch = pitchof w
  let texture = std.wgpu.device.createtexture g scene.device std.wgpu.TextureDescriptor { std.wgpu.Extent3D { w, h, 1 }, std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC + std.wgpu.TEXTURE_TEXTURE_BINDING }
  targets[t] = Target { w = w, h = h, pitch = pitch, texture = texture, view = std.wgpu.texture.createview g texture, readback = std.wgpu.device.createbuffer g scene.device std.wgpu.BufferDescriptor { u64 pitch * u64 h, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST } }
}

-- The bytes of a row of w pixels read back: w * 8 up to a multiple of
-- 256.
fn pitchof w u32 -> u32 = (w * 8 + 255) / 256 * 256

-- The textures follow the resources: one whose resource is gone, is
-- another by now, or whose sender is gone or another client in its slot,
-- is released; and a resource a client sent is made a texture from that
-- client's object of it.
fn sync g ref std.wgpu.Gpu, c ref std.scene.host.PeerCaps, next int = {
  for p in 0..std.scene.host.RESOURCES * std.scene.host.CLIENTS {
    let i = p / std.scene.host.CLIENTS
    let k = p % std.scene.host.CLIENTS
    if retired[p].made then {
      std.wgpu.bindgroup.release g retired[p].image.group
      std.wgpu.textureview.release g retired[p].image.view
      std.wgpu.texture.release g retired[p].image.texture
      retired[p] = Image { }
    }
    let sent = std.scene.host.resources[i].used && std.scene.host.resources[i].sent[k]
    if images[p].made && (!sent || std.scene.host.resources[i].serial != images[p].serial || std.scene.host.clients[k].gen != images[p].gen) then {
      retired[p] = images[p]
      images[p] = Image { }
    }
    if sent && !images[p].made then {
      if let o = c.res[p] then {
        images[p] = Image { made = true, image = std.canvas.picture g scene.renderer std.scene.host.resources[i].r.w std.scene.host.resources[i].r.h (if std.scene.host.resources[i].r.format == std.scene.FORMAT_RGBA16F then std.wgpu.FORMAT_RGBA16FLOAT else if std.scene.host.resources[i].r.kind == u32 std.scene.OutlineResource then std.wgpu.FORMAT_RGBA8UNORM else std.wgpu.FORMAT_RGBA8UNORM_SRGB) o.bytes[0..int std.scene.host.resources[i].r.size] }
        if std.scene.host.resources[i].r.format != std.scene.FORMAT_RGBA16F && std.scene.host.resources[i].r.kind != u32 std.scene.OutlineResource then c.res[p] = Some o
      }
      if !images[p].made then std.scene.host.fail "a resource with no object to make its texture of"
      images[p].serial = std.scene.host.resources[i].serial
      images[p].gen = std.scene.host.clients[k].gen
    }
    groups[next][p] = images[p].image.group
  }
}

-- Frame f onto a target: black, then every client's root in its tile,
-- its motions advanced to f first, then the cursor: a
-- part for as much of it as the buffer holds, until it is whole. Onto
-- SurfaceTarget the target is the texture of this tick's drawable, which the
-- compositor draws at a tick that says one is there (docs/m7.md 6), and
-- the frame is presented; onto DisplayTarget or PictureTarget it is the renderer's
-- own, for capture, at the display's scale or a pixel a unit. The
-- uniform says which.
fn frame g ref std.wgpu.Gpu, f ref std.scene.host.Snapshot, onto TargetKind = {
  let tosurface = onto == SurfaceTarget
  let t = int (u32 onto)
  let s = if tosurface then std.canvas.Screen { w = scene.width, h = scene.height, halves = f.scale } else std.canvas.Screen { w = targets[t].w, h = targets[t].h, halves = (if onto == PictureTarget then 2 else f.scale) }
  std.canvas.begin g scene.renderer batch s
  var texture = std.wgpu.Texture { }
  var view = if tosurface then std.wgpu.TextureView { } else targets[t].view
  if tosurface then {
    texture = std.wgpu.surface.getcurrenttexture g scene.surface
    view = std.wgpu.texture.createview g texture
  }
  for i in 0..f.drawn {
    let r = ref f.rows[i]
    let n = ref r.tree.node
    let most = if n.kind == std.scene.Text then int n.textsize else if n.kind == std.scene.GlyphRun then int n.textsize / std.scene.PLACEMENT else 1
    if batch.count + most > std.canvas.INSTANCES then std.canvas.part g scene.renderer batch scene.cursor.group view
    let dim = if r.dim then std.canvas.FLAG_DIM else u32 0
    if n.kind == std.scene.Rect then std.canvas.rect batch r.clip r.x r.y (int n.w) (int n.h) (std.scene.host.clampalpha n.color) dim else if n.kind == std.scene.Image then {
      let source = std.canvas.Clip { int n.srcx, int n.srcy, int (n.srcx + n.srcw), int (n.srcy + n.srch) }
      std.canvas.image batch r.clip r.x r.y (int n.w) (int n.h) source groups[f.id % 2][r.resource * std.scene.host.CLIENTS + r.slot] dim
    } else if n.kind == std.scene.Outline && r.tree.vish != 0 then {
      std.canvas.contour batch r.clip r.x r.y (int n.w) (int n.h) (std.scene.host.clampalpha n.color) groups[f.id % 2][r.resource * std.scene.host.CLIENTS + r.slot] dim
    } else if n.kind == std.scene.GlyphRun && r.tree.vish != 0 then {
      glyphs.draw g r dim view
    } else if n.kind == std.scene.Text && r.tree.vish != 0 then {
      let face = f.faces[r.resource]
      let bytes = r.tree.text[0..int n.textsize]
      var pen = 0
      var offset = 0
      while offset < bytes.len && r.x + pen < r.clip.x1 {
        let glyph, next = std.text.place face bytes offset pen
        std.canvas.glyph batch r.clip r.x (r.y + face.baseline) face glyph (std.scene.host.clampalpha n.color) groups[f.id % 2][r.resource * std.scene.host.CLIENTS + r.slot] dim
        pen = pen + face.cellw
        offset = next
      }
    }
  }
  if f.cursor then {
    if batch.count == std.canvas.INSTANCES then std.canvas.part g scene.renderer batch scene.cursor.group view
    std.canvas.image batch std.canvas.Clip { 0, 0, int f.w, int f.h } f.px f.py 11 19 std.canvas.Clip { 0, 0, 11, 19 } scene.cursor.group 0
  }
  std.canvas.part g scene.renderer batch scene.cursor.group view
  if tosurface then {
    std.wgpu.textureview.release g view
    std.wgpu.surface.present g scene.surface
    std.wgpu.texture.release g texture
  }
}

-- The fixed-size XRGB8888 Display. The scene texture can be read back
-- separately for the inspector's HDR picture of the very same frame.
global sdr Target = Target { }

global sdrpipeline std.wgpu.RenderPipeline
global sdrgroup std.wgpu.BindGroup

fn startdisplay g ref std.wgpu.Gpu = {
  let t = targets[int (u32 DisplayTarget)]
  let device = scene.device
  let module = std.wgpu.device.createshadermodule g device SDR_SHADER
  var colors = arr 1 std.wgpu.ColorTargetState
  colors[0] = std.wgpu.ColorTargetState { format = std.wgpu.FORMAT_BGRA8UNORM, writemask = std.wgpu.COLOR_WRITE_ALL }
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  var attrs = arr 1 std.wgpu.VertexAttribute
  sdrpipeline = std.wgpu.device.createrenderpipeline g device std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..0] attrs[0..0] "fs" colors[0..1]
  let layout = std.wgpu.renderpipeline.getbindgrouplayout g sdrpipeline 0
  var entries = arr 1 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, textureview = t.view }
  sdrgroup = std.wgpu.device.createbindgroup g device layout entries[0..1]
  let texture = std.wgpu.device.createtexture g device std.wgpu.TextureDescriptor { std.wgpu.Extent3D { t.w, t.h, 1 }, std.wgpu.FORMAT_BGRA8UNORM, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  sdr = Target { w = t.w, h = t.h, pitch = t.w * 4, texture = texture, view = std.wgpu.texture.createview g texture, readback = std.wgpu.device.createbuffer g device std.wgpu.BufferDescriptor { u64 t.w * u64 t.h * 4, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST } }
  std.wgpu.bindgrouplayout.release g layout
  std.wgpu.shadermodule.release g module
}

fn display g ref std.wgpu.Gpu, px view byte = {
  let encoder = std.wgpu.device.createcommandencoder g scene.device
  var colors = arr 1 std.wgpu.RenderPassColorAttachment
  colors[0] = std.wgpu.RenderPassColorAttachment { view = sdr.view, loadop = std.wgpu.LOAD_CLEAR, storeop = std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder colors[0..1]
  std.wgpu.renderpass.setpipeline g pass sdrpipeline
  std.wgpu.renderpass.setbindgroup g pass 0 sdrgroup
  std.wgpu.renderpass.draw g pass 3 1 0 0
  std.wgpu.renderpass.end g pass
  std.wgpu.renderpass.release g pass
  copyout g encoder sdr px
}

-- Target t as the frame drawn left it into px, rows of its pitch, a
-- frame buffer of the Display or the tree object's picture: copied to a
-- buffer whose mapped range is px, where the bytes arrive
-- (std.wgpu.buffer.mapasync). Returns once they have.
fn capture g ref std.wgpu.Gpu, target Target, px view byte = copyout g (std.wgpu.device.createcommandencoder g scene.device) target px

fn copyout g ref std.wgpu.Gpu, encoder std.wgpu.CommandEncoder, target Target, px view byte = {
  std.wgpu.commandencoder.copytexturetobuffer g encoder std.wgpu.TexelCopyTextureInfo { texture = target.texture } std.wgpu.TexelCopyBufferInfo { target.readback, 0, target.pitch, target.h } std.wgpu.Extent3D { target.w, target.h, 1 }
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g scene.queue commands
  std.wgpu.commandbuffer.release g commands
  std.wgpu.commandencoder.release g encoder
  let size = int target.pitch * int target.h
  if !std.wgpu.buffer.mapasync g target.readback std.wgpu.MAP_READ 0 (u64 size) px[0..size] then std.scene.host.fail "the frame was not read back"
  std.wgpu.buffer.unmap g target.readback
}

-- What the device said: nothing, or the compositor ends.
fn said g ref std.wgpu.Gpu = select {
  recv g.events e => {
    print "compositor: FAILED: the GPU's device: "
    std.wgpu.say e
    exit 1
  }
  default => { }
}
