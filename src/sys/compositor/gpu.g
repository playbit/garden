-- sys.compositor.gpu: the compositor's renderer on the GPU (docs/m7.md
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
-- pixels each way, 0.5 to 4 by halves (sys.compositor, halves), which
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
const SHADER str = "@group(0) @binding(0) var<uniform> screen: vec4<u32>;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Quad {\n    @builtin(position) position: vec4<f32>,\n    @location(0) @interpolate(flat) source: vec4<u32>,\n    @location(1) @interpolate(flat) origin: vec2<i32>,\n    @location(2) @interpolate(flat) limit: vec2<u32>,\n    @location(3) @interpolate(flat) paint: vec4<u32>,\n};\n@vertex\nfn vs(@builtin(vertex_index) v: u32, @location(0) box: vec4<i32>, @location(1) source: vec4<u32>, @location(2) origin: vec2<u32>, @location(3) limit: vec2<u32>, @location(4) paint: vec4<u32>) -> Quad {\n    let x = f32(select(box.x, box.z, v == 1u || v == 4u || v == 5u) * i32(screen.z)) / 2.0;\n    let y = f32(select(box.y, box.w, v == 2u || v == 3u || v == 5u) * i32(screen.z)) / 2.0;\n    var q: Quad;\n    q.position = vec4<f32>(x / f32(screen.x) * 2.0 - 1.0, 1.0 - y / f32(screen.y) * 2.0, 0.0, 1.0);\n    q.source = source;\n    q.origin = bitcast<vec2<i32>>(origin);\n    q.limit = limit;\n    q.paint = paint;\n    return q;\n}\nfn at(d: u32, step: u32) -> u32 {\n    let h = screen.z;\n    return d / h * step + d % h * step / h;\n}\nstruct Axis {\n    first: u32,\n    n: u32,\n    a: u32,\n    b: u32,\n    span: u32,\n    out: u32,\n};\nfn axis(d0: i32, step: u32, end: u32) -> Axis {\n    var s: Axis;\n    let d1 = u32(d0 + 2);\n    var before = 0u;\n    if (d0 < 0) {\n        before = at(u32(-d0), step);\n    }\n    s.a = at(u32(max(d0, 0)), step);\n    var b = at(d1, step);\n    if (b <= s.a) {\n        b = s.a + 1u;\n    }\n    s.b = min(b, end);\n    s.span = before + b - s.a;\n    s.out = (before + b - s.b) * 128u / s.span;\n    s.first = s.a >> 16u;\n    s.n = 0u;\n    if (s.b > s.a) {\n        s.n = ((s.b - 1u) >> 16u) - s.first + 1u;\n    }\n    if (s.n > 16u) {\n        s.n = 16u;\n        s.span = 0u;\n        s.out = 0u;\n    }\n    return s;\n}\nfn weight(s: Axis, i: u32) -> u32 {\n    if (s.span == 0u) {\n        return 1u;\n    }\n    let t = (s.first + i) << 16u;\n    return (min(s.b, t + 65536u) - max(s.a, t)) * 128u / s.span;\n}\nfn premultiply(c: vec4f) -> vec4f {\n    return vec4f(c.rgb * c.a, c.a);\n}\n@fragment\nfn fs(q: Quad) -> @location(0) vec4<f32> {\n    let kind = q.paint.z & 3u;\n    let color = premultiply(vec4f(unpack2x16float(q.paint.x), unpack2x16float(q.paint.y)));\n    var v = color;\n    if (kind != 0u) {\n        let d = vec2<i32>(q.position.xy) * 2 - q.origin * i32(screen.z);\n        let ax = axis(d.x, q.source.z, (q.limit.x - q.source.x) << 16u);\n        let ay = axis(d.y, q.source.w, (q.limit.y - q.source.y) << 16u);\n        var sum = vec4f(0.0);\n        var wx = ax.out;\n        for (var i = 0u; i < ax.n; i++) {\n            wx += weight(ax, i);\n        }\n        var wy = ay.out;\n        for (var j = 0u; j < ay.n; j++) {\n            let y = weight(ay, j);\n            wy += y;\n            for (var i = 0u; i < ax.n; i++) {\n                let texel = textureLoad(image, q.source.xy + vec2<u32>(ax.first + i, ay.first + j), 0);\n                sum += premultiply(texel) * f32(weight(ax, i) * y);\n            }\n        }\n        let total = wx * wy;\n        if (total == 0u) { discard; }\n        v = sum / f32(total);\n        if (kind == 2u) { v = color * v.a; }\n    }\n    if (v.a == 0.0) { discard; }\n    if ((q.paint.z & 4u) != 0u) {\n        let grey = dot(v.rgb, vec3f(0.22897456, 0.69173852, 0.07928691)) * 0.5;\n        v = vec4f(vec3f(grey), v.a);\n    }\n    return v;\n}\n"

-- Only the memory Display needs this conversion, after the whole scene is blended.
const SDR_SHADER str = "@group(0) @binding(0) var scene: texture_2d<f32>;\n@vertex\nfn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {\n    return vec4f(f32(i32((i & 1u) * 4u) - 1), f32(i32((i >> 1u) * 4u) - 1), 0.0, 1.0);\n}\n@fragment\nfn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {\n    let p3 = textureLoad(scene, vec2i(p.xy), 0).rgb;\n    let srgb = mat3x3f(vec3f(1.22494018, -0.04205695, -0.01963755),\n                       vec3f(-0.22494018, 1.04205695, -0.07863605),\n                       vec3f(0.0, 0.0, 1.09827360)) * p3;\n    let c = clamp(srgb, vec3f(0.0), vec3f(1.0));\n    let encoded = select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, 12.92 * c, c <= vec3f(0.0031308));\n    return vec4f(encoded, 1.0);\n}\n"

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

type QuadKind = enum u32 SolidQuad#0 | ImageQuad#1 | GlyphQuad#2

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

-- A texture the shader reads, and the bind group that has it beside the
-- uniform; serial and gen say which resource it was made of and which
-- client's object of it.
type Image = rec
  made bool,
  serial int,
  gen int,
  texture std.wgpu.Texture,
  view std.wgpu.TextureView,
  group std.wgpu.BindGroup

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
  pipeline std.wgpu.RenderPipeline,
  layout std.wgpu.BindGroupLayout,
  screen std.wgpu.Buffer,
  instances std.wgpu.Buffer,
  cursor Image

global scene Scene = Scene { }

-- A target of the renderer's own and the buffer it is read back
-- through, made at its first use and anew at another size (maketarget):
-- w by h pixels, pitch the bytes of a row read back. DisplayTarget's is the
-- Display's size, without a window, which a frame is drawn into at the
-- display's scale; PictureTarget's the display's size in units, a pixel a
-- unit, for the tree object's picture (sys.compositor, takepicture).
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

-- The uniform as it was written last: a frame onto another target
-- writes it anew.
global written Screen = Screen { }

-- The resources' textures, one for each client that sent the resource,
-- at resource * CLIENTS + slot, as the compositor holds their objects.
global images arr 1344 Image = arr 1344 Image

-- The instances written and not yet drawn, how many, and for each the
-- texture it reads: 0 for none, a rect, 1 and its place in images, or
-- USE_CURSOR.
global staged arr 393216 byte

global uses arr 6144 u16 = arr 6144 u16
global count int = 0

-- FLAG_DIM while the walk is in the tree of a client shown dimmed, else
-- 0: what quad adds to an instance's kind.
global dimmed u32 = 0

const USE_CURSOR int = 1345

-- Whether the frame being drawn has a pass behind it: the first clears
-- the target, the others draw over what is there.
global cleared bool = false

-- Where the walk of the frame being drawn stands: the client whose tree
-- it is in, whether that tree's walk has begun, and how much of the
-- walks' stack it holds.
global client int = 0

global begun bool = false
global sp int = 0

-- The device, the pipeline, the buffers, the cursor's texture and the
-- target: the window's surface when there is one, s, which fit
-- configures, else a texture of the Display's size and the buffer it is
-- read back through.
fn start g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  let adapter = try std.wgpu.requestadapter g
  let device = try std.wgpu.adapter.requestdevice g adapter
  let module = std.wgpu.device.createshadermodule g device SHADER
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  buffers[0] = std.wgpu.VertexBufferLayout { u64 INSTANCE, std.wgpu.STEP_INSTANCE, 5 }
  var attributes = arr 5 std.wgpu.VertexAttribute
  attributes[0] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_SINT32X4, 0, 0 }
  attributes[1] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_UINT32X4, 16, 1 }
  attributes[2] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_UINT32X2, 32, 2 }
  attributes[3] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_UINT32X2, 40, 3 }
  attributes[4] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_UINT32X4, 48, 4 }
  let over = std.wgpu.BlendComponent { std.wgpu.BLENDOP_ADD, std.wgpu.BLEND_ONE, std.wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 std.wgpu.ColorTargetState
  targets[0] = std.wgpu.ColorTargetState { std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.COLOR_WRITE_ALL, std.wgpu.BlendState { over, over } }
  let pipeline = std.wgpu.device.createrenderpipeline g device std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..1] attributes[0..5] "fs" targets[0..1]
  let queue = std.wgpu.device.getqueue g device
  let screen = std.wgpu.device.createbuffer g device std.wgpu.BufferDescriptor { 16, std.wgpu.BUFFER_UNIFORM + std.wgpu.BUFFER_COPY_DST }
  scene = Scene { device = device, queue = queue, pipeline = pipeline, layout = std.wgpu.renderpipeline.getbindgrouplayout g pipeline 0, screen = screen, instances = std.wgpu.device.createbuffer g device std.wgpu.BufferDescriptor { u64 STAGED, std.wgpu.BUFFER_VERTEX + std.wgpu.BUFFER_COPY_DST } }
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
  scene.cursor = picture g 11 19 std.scene.FORMAT_RGBA8 arrow[0..836]
  std.wgpu.shadermodule.release g module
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

-- A texture of w by h from its bytes, RGBA, rows top down, and its bind
-- group.
fn picture g ref std.wgpu.Gpu, w u32, h u32, format u32, bytes view byte -> Image = {
  let size = std.wgpu.Extent3D { w, h, 1 }
  let hdr = format == std.scene.FORMAT_RGBA16F
  let texture = std.wgpu.device.createtexture g scene.device std.wgpu.TextureDescriptor { size, (if hdr then std.wgpu.FORMAT_RGBA16FLOAT else std.wgpu.FORMAT_RGBA8UNORM_SRGB), std.wgpu.TEXTURE_TEXTURE_BINDING + std.wgpu.TEXTURE_COPY_DST }
  std.wgpu.queue.writetexture g scene.queue std.wgpu.TexelCopyTextureInfo { texture = texture } bytes std.wgpu.TexelCopyBufferLayout { 0, w * (if hdr then 8 else 4) } size
  let view = std.wgpu.texture.createview g texture
  var entries = arr 2 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = scene.screen, size = 16 }
  entries[1] = std.wgpu.BindGroupEntry { binding = 1, textureview = view }
  Image { made = true, texture = texture, view = view, group = std.wgpu.device.createbindgroup g scene.device scene.layout entries[0..2] }
}

-- The textures follow the resources: one whose resource is gone, is
-- another by now, or whose sender is gone or another client in its slot,
-- is released; and a resource a client sent is made a texture from that
-- client's object of it.
fn sync g ref std.wgpu.Gpu, c ref Caps = {
  for p in 0..RESOURCES * CLIENTS {
    let i = p / CLIENTS
    let k = p % CLIENTS
    let sent = resources[i].used && resources[i].sent[k]
    if images[p].made && (!sent || resources[i].serial != images[p].serial || clients[k].gen != images[p].gen) then {
      std.wgpu.bindgroup.release g images[p].group
      std.wgpu.textureview.release g images[p].view
      std.wgpu.texture.release g images[p].texture
      images[p] = Image { }
    }
    if sent && !images[p].made then {
      if let o = c.res[p] then {
        images[p] = picture g resources[i].r.w resources[i].r.h resources[i].r.format o.bytes[0..int resources[i].r.size]
        if resources[i].r.format != std.scene.FORMAT_RGBA16F then c.res[p] = Some o
      }
      if !images[p].made then fail "a resource with no object to make its texture of"
      images[p].serial = resources[i].serial
      images[p].gen = clients[k].gen
    }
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
fn frame g ref std.wgpu.Gpu, c ref Caps, f int, onto TargetKind = {
  sync g c
  count = 0
  cleared = false
  client = 0
  begun = false
  stillmoving = 0
  let tosurface = onto == SurfaceTarget
  let t = int (u32 onto)
  let s = if tosurface then Screen { w = scene.width, h = scene.height, halves = u32 halves } else Screen { w = targets[t].w, h = targets[t].h, halves = (if onto == PictureTarget then 2 else u32 halves) }
  if s.w != written.w || s.h != written.h || s.halves != written.halves then {
    std.wgpu.queue.writebuffer g scene.queue scene.screen 0 (encode s)
    written = s
  }
  var texture = std.wgpu.Texture { }
  var view = if tosurface then std.wgpu.TextureView { } else targets[t].view
  if tosurface then {
    texture = std.wgpu.surface.getcurrenttexture g scene.surface
    view = std.wgpu.texture.createview g texture
  }
  var whole = false
  while !whole {
    whole = fill f
    part g view
  }
  if tosurface then {
    std.wgpu.textureview.release g view
    std.wgpu.surface.present g scene.surface
    std.wgpu.texture.release g texture
  }
}

-- Instances into the buffer from where the walk stands, until the buffer
-- has no room for the next node, false, or the frame is whole, true: the
-- clients' trees in the order of their tiles, then the cursor, for which
-- the walk leaves an instance free.
fn fill f int -> bool = {
  while client < CLIENTS {
    if tiled client then {
      let tile = tileof client
      if !begun then {
        advance client f
        if client == home then { for s in 0..CLIENTS { if shownby[s] != 0 then advance s f } }
        walks[0] = Walk { id = clients[client].rootfirst, ox = tile.x0, oy = tile.y0, k = tile, slot = client }
        sp = 1
        begun = true
      }
      if !walk () then return false
    }
    client = client + 1
    begun = false
  }
  dimmed = 0
  if cursorshown then {
    let b = clipto Clip { 0, 0, int mode.w, int mode.h } pointerx pointery 11 19
    if b.x0 < b.x1 && b.y0 < b.y1 then quad b Instance { stepx = 65536, stepy = 65536, originx = i32 pointerx, originy = i32 pointery, limitx = 11, limity = 19, kind = u32 ImageQuad } USE_CURSOR
  }
  true
}

-- A client's tree from where its walk stands, depth first, a node
-- before its children, the children in order, then the next sibling, a
-- group moving and scrolling its children and clipping them when it has
-- a size, a CELL node of the home's the tree of the client it shows,
-- from the node's origin and clipped to its box, which is that client's
-- tile; a quad per rect and image and
-- one per glyph: true when the tree is walked, false when the buffer has
-- no room for the next node's instances, a text's being one a byte at
-- most, with the cursor's kept free. The node stays on the stack then.
fn walk -> bool = {
  while sp != 0 {
    let e = walks[sp - 1]
    if e.id == 0 then {
      sp = sp - 1
      continue
    }
    let k = e.slot
    let i = node k (u32 e.id)
    let kind = nodes[i].n.kind
    let most = if kind == std.scene.Text then int nodes[i].n.textsize else 1
    if count + most >= INSTANCES then return false
    let x = e.ox + int nodes[i].curx
    let y = e.oy + int nodes[i].cury
    dimmed = if e.dim then FLAG_DIM else 0
    if kind == std.scene.Rect then rect e.k x y i else if kind == std.scene.Image then image k e.k x y i else if kind == std.scene.Text then text k e.k x y i
    var next = e
    next.id = nodes[i].nextsibling
    walks[sp - 1] = next
    if kind == std.scene.Group then {
      var cl = e.k
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl x y (int nodes[i].n.w) (int nodes[i].n.h)
      walks[sp] = Walk { id = nodes[i].firstchild, ox = x + int nodes[i].cursx, oy = y + int nodes[i].cursy, k = cl, slot = k, dim = e.dim }
      sp = sp + 1
    }
    if kind == std.scene.Cell then {
      let s = embedded k (u32 e.id)
      if s >= 0 then {
        walks[sp] = Walk { id = clients[s].rootfirst, ox = x, oy = y, k = clipto e.k x y (int nodes[i].n.w) (int nodes[i].n.h), slot = s, dim = e.dim || nodes[i].n.flags & std.scene.NODE_DIM != 0 }
        sp = sp + 1
      }
    }
  }
  true
}

-- Node i, a rect at (x, y), within the clip: nothing for a color of no
-- alpha.
fn rect k Clip, x int, y int, i int = {
  let color = clampalpha nodes[i].n.color
  let b = clipto k x y (int nodes[i].n.w) (int nodes[i].n.h)
  if b.x0 >= b.x1 || b.y0 >= b.y1 || color >> 48 == 0 then return
  quad b Instance { color = color, kind = u32 SolidQuad } 0
}

-- Node i of client slot, an image at (x, y): its source rectangle
-- scaled to its size, a step in 16.16 a unit, out of the client's own
-- texture of the resource, straight RGBA, rows top down, where the
-- clip leaves the box.
fn image slot int, k Clip, x int, y int, i int = {
  let n = nodes[i].n
  if n.w == 0 || n.h == 0 then return
  let b = clipto k x y (int n.w) (int n.h)
  if b.x0 >= b.x1 || b.y0 >= b.y1 then return
  quad b Instance { srcx = n.srcx, srcy = n.srcy, stepx = u32 (int n.srcw * 65536 / int n.w), stepy = u32 (int n.srch * 65536 / int n.h), originx = wrap x, originy = wrap y, limitx = n.srcx + n.srcw, limity = n.srcy + n.srch, kind = u32 ImageQuad } ((int nodes[i].resource - 1) * CLIENTS + slot + 1)
}

-- Node i of client slot, text at (x, y): a quad a code point, cell after
-- cell, each the glyph's cell of the font's atlas, tinted by the node's
-- color, the glyph's alpha its coverage, a code point the font lacks its
-- last glyph; nothing of a line the clip leaves none of, or of what is
-- to the clip's right.
fn text slot int, k Clip, x int, y int, i int = {
  let ri = int nodes[i].resource - 1
  let f = resources[ri].r
  let color = clampalpha nodes[i].n.color
  if y >= k.y1 || y + int f.cellh <= k.y0 then return
  var gx = x
  var b = 0
  while b < int nodes[i].n.textsize && gx < k.x1 {
    let cp, len = codepoint i b
    b = b + len
    let glyph = if cp >= f.first && cp - f.first < f.count then cp - f.first else f.count - 1
    let box = clipto k gx y (int f.cellw) (int f.cellh)
    if box.x0 < box.x1 && box.y0 < box.y1 then quad box Instance { srcx = glyph * f.cellw, stepx = 65536, stepy = 65536, originx = wrap gx, originy = wrap y, limitx = (glyph + 1) * f.cellw, limity = f.cellh, color = color, kind = u32 GlyphQuad } (ri * CLIENTS + slot + 1)
    gx = gx + int f.cellw
  }
}

-- One more instance, q on the box b, reading the texture use names.
fn quad b Clip, q Instance, use int = {
  var v = q
  v.kind = v.kind | dimmed
  v.x0 = i32 b.x0
  v.y0 = i32 b.y0
  v.x1 = i32 b.x1
  v.y1 = i32 b.y1
  store staged[0..STAGED] (count * INSTANCE) v
  uses[count] = u16 use
  count = count + 1
}

-- The instances written since the last part, drawn onto view in one
-- pass and submitted: a draw for each run of them that reads one
-- texture, a rect going with either neighbour, since it reads none.
fn part g ref std.wgpu.Gpu, view std.wgpu.TextureView = {
  if count != 0 then std.wgpu.queue.writebuffer g scene.queue scene.instances 0 staged[0..count * INSTANCE]
  let encoder = std.wgpu.device.createcommandencoder g scene.device
  var attachments = arr 1 std.wgpu.RenderPassColorAttachment
  attachments[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, (if cleared then std.wgpu.LOAD_LOAD else std.wgpu.LOAD_CLEAR), std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  std.wgpu.renderpass.setpipeline g pass scene.pipeline
  std.wgpu.renderpass.setvertexbuffer g pass 0 scene.instances 0 std.wgpu.WHOLE_SIZE
  var i = 0
  while i < count {
    var use = int uses[i]
    var j = i + 1
    while j < count && (uses[j] == 0 || use == 0 || int uses[j] == use) {
      if use == 0 then use = int uses[j]
      j = j + 1
    }
    std.wgpu.renderpass.setbindgroup g pass 0 (if use == 0 || use == USE_CURSOR then scene.cursor.group else images[use - 1].group)
    std.wgpu.renderpass.draw g pass 6 (u32 (j - i)) 0 (u32 i)
    i = j
  }
  std.wgpu.renderpass.end g pass
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g scene.queue commands
  std.wgpu.commandbuffer.release g commands
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g encoder
  cleared = true
  count = 0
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
  if !std.wgpu.buffer.mapasync g target.readback std.wgpu.MAP_READ 0 (u64 size) px[0..size] then fail "the frame was not read back"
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
