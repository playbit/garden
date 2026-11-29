-- A room with a sliding door. World coordinates are metres, with Y up.
-- W/S approach and retreat, A/D strafe, Q/E turn, Space slides the door.
-- Walk through the opening to finish. Escape leaves, R resets the room.
type Boot = rec
  kind u32,
  cell u32,
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  send opt wchan arr byte,
  recv opt rchan arr byte,
  gpusend opt wchan std.wgpu.Note,
  gpurecv opt rchan std.wgpu.Note

type Owner = rec display cap Display

type Mode = rec
  w u32,
  h u32,
  pitch u32,
  format u32,
  period u64,
  frame u64,
  shown u64

type Shown = rec frame u64, when u64, period u64

type Camera = rec
  x f32,
  z f32,
  yaw f32,
  aspect f32,
  opening f32,
  pad arr 3 f32

type Panel = rec
  x f32,
  y f32,
  z f32,
  w f32,
  h f32,
  material f32,
  glyph f32,
  pad f32

type Room = rec
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  pipeline std.wgpu.RenderPipeline,
  uniform std.wgpu.Buffer,
  mesh std.wgpu.Buffer,
  group std.wgpu.BindGroup

type Depth = rec texture std.wgpu.Texture, view std.wgpu.TextureView

const DOOR u32 = 9
const GLYPHS u32 = 10
const COUNT u32 = 14
const INK u32 = 0xffffcc66
const METAL u32 = 0xff206060
const BOARD u32 = 0xff14262b

global eye Camera = Camera { x = 0.9, z = 4.0 }
global open bool
global heading int

fn main = {
  let out, boot = endpoint Boot
  var dm = try recv boot
  assert dm.kind == u32 sys.BootDisplay
  if let d = dm.display then {
    var owner = Owner { d }
    let im = try recv boot
    assert im.kind == u32 sys.BootInput
    assert im.input
    let input = inputs sys.InputRecord
    var gpu = try recv boot
    while gpu.kind != u32 sys.BootGpuCell { gpu = try recv boot }
    if let tx = gpu.gpusend then {
      if let rx = gpu.gpurecv then std.wgpu.runsurfaceon tx rx { g surface =>
        let room = make g
        if let s = surface then play g room s (clone input) else proof g room owner
      } else panic "missing GPU receive endpoint"
    } else panic "missing GPU send endpoint"
  } else panic "missing Display"
}

fn make g ref std.wgpu.Gpu -> Room = {
  let adapter = try std.wgpu.requestadapter g
  let dev = try std.wgpu.adapter.requestdevice g adapter
  let q = std.wgpu.device.getqueue g dev
  let module = std.outline.gpu.module g dev SHADER
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  buffers[0] = std.wgpu.VertexBufferLayout { 32, std.wgpu.STEP_INSTANCE, 4 }
  var attrs = arr 4 std.wgpu.VertexAttribute
  for i in 0..4 {
    attrs[i] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_FLOAT32X2, u64 (i * 8), u32 i }
  }
  let over = std.wgpu.BlendComponent { std.wgpu.BLENDOP_ADD, std.wgpu.BLEND_ONE, std.wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var colors = arr 1 std.wgpu.ColorTargetState
  colors[0] = std.wgpu.ColorTargetState { format = std.wgpu.FORMAT_BGRA8UNORM, writemask = std.wgpu.COLOR_WRITE_ALL, blend = std.wgpu.BlendState { over, over } }
  let pipe = std.wgpu.device.createrenderpipeline g dev std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module, topology = std.wgpu.TOPOLOGY_TRIANGLE_LIST, depth = Some std.wgpu.DepthState { std.wgpu.FORMAT_DEPTH24PLUS, true, std.wgpu.COMPARE_LESS } } "vs" buffers attrs "fs" colors
  var panels = arr 14 Panel
  panels[0] = Panel { x = -4, y = 3, z = 0, w = 2, h = 3 }
  panels[1] = Panel { x = 0, y = 3, z = 0, w = 4, h = 3 }
  panels[2] = Panel { x = -2, y = 3, z = 0, w = 2, h = 0.2 }
  panels[3] = Panel { x = -4, y = 3, z = -4, w = 8, h = 3 }
  panels[4] = Panel { x = -4, y = 0, z = -4, w = 8, h = 12, material = 1 }
  panels[5] = Panel { x = -4, y = 3, z = -4, w = 8, h = 12, material = 2 }
  panels[6] = Panel { x = -4, y = 3, z = -4, w = 12, h = 3, material = 3 }
  panels[7] = Panel { x = 4, y = 3, z = -4, w = 12, h = 3, material = 3 }
  panels[8] = Panel { x = 0.11, y = 1.99, z = 0.02, w = 1.62, h = 0.97, material = 4 }
  panels[int DOOR] = Panel { x = -2, y = 2.8, z = 0.45, w = 2, h = 2.8, material = 5 }
  var font = arr std.text.inter.SIZE byte
  std.text.inter.bytes font
  let face = try std.text.truetype.open font
  var atlas = arr 16384 byte
  var end = 0
  var pen = 0
  let unit = f32 0.00032
  for i in 0..4 {
    let id = try std.text.truetype.glyph font face (u32 "EXIT"[i])
    var path = try std.text.truetype.path font face id 0
    let prepared = try std.outline.prepare path atlas end
    let b = prepared.bounds
    panels[int GLYPHS + i] = Panel { x = 0.18 + (f32 pen + b.x) * unit, y = 1.25 - b.y * unit, z = 0.04, w = b.w * unit, h = b.h * unit, material = 6, glyph = f32 prepared.first }
    end = prepared.end
    pen = pen + std.text.truetype.advance font face id
  }
  let height = (end + std.outline.WIDTH - 1) / std.outline.WIDTH
  let extent = std.wgpu.Extent3D { u32 std.outline.WIDTH, u32 height, 1 }
  let tex = std.wgpu.device.createtexture g dev std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_RGBA8UNORM, std.wgpu.TEXTURE_COPY_DST + std.wgpu.TEXTURE_TEXTURE_BINDING }
  std.wgpu.queue.writetexture g q std.wgpu.TexelCopyTextureInfo { texture = tex } atlas[0..height * std.outline.WIDTH * 4] std.wgpu.TexelCopyBufferLayout { 0, extent.width * 4 } extent
  let uniform = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 32, std.wgpu.BUFFER_UNIFORM + std.wgpu.BUFFER_COPY_DST }
  let mesh = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { u64 COUNT * 32, std.wgpu.BUFFER_VERTEX + std.wgpu.BUFFER_COPY_DST }
  std.wgpu.queue.writebuffer g q mesh 0 (encode panels)
  var entries = arr 2 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 32 }
  entries[1] = std.wgpu.BindGroupEntry { binding = 1, textureview = std.wgpu.texture.createview g tex }
  let layout = std.wgpu.renderpipeline.getbindgrouplayout g pipe 0
  Room { dev, q, pipe, uniform, mesh, std.wgpu.device.createbindgroup g dev layout entries }
}

fn depth g ref std.wgpu.Gpu, room Room, w u32, h u32 -> Depth = {
  let tex = std.wgpu.device.createtexture g room.device std.wgpu.TextureDescriptor { std.wgpu.Extent3D { w, h, 1 }, std.wgpu.FORMAT_DEPTH24PLUS, std.wgpu.TEXTURE_RENDER_ATTACHMENT }
  Depth { tex, std.wgpu.texture.createview g tex }
}

fn draw g ref std.wgpu.Gpu, r Room, color std.wgpu.Texture, d Depth, reverse bool = {
  std.wgpu.queue.writebuffer g r.queue r.uniform 0 (encode eye)
  let view = std.wgpu.texture.createview g color
  let enc = std.wgpu.device.createcommandencoder g r.device
  var colors = arr 1 std.wgpu.RenderPassColorAttachment
  colors[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 0.06, 0.10, 0.10, 1 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.renderpass g enc colors (Some std.wgpu.DepthAttachment { d.view, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE, 1 })
  std.wgpu.renderpass.setpipeline g pass r.pipeline
  std.wgpu.renderpass.setbindgroup g pass 0 r.group
  std.wgpu.renderpass.setvertexbuffer g pass 0 r.mesh 0 (u64 COUNT * 32)
  std.wgpu.renderpass.draw g pass 6 DOOR 0 0
  if reverse then std.wgpu.renderpass.draw g pass 6 1 0 DOOR
  std.wgpu.renderpass.draw g pass 6 4 0 GLYPHS
  if !reverse then std.wgpu.renderpass.draw g pass 6 1 0 DOOR
  std.wgpu.renderpass.end g pass
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g r.queue cmd
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g enc
  std.wgpu.textureview.release g view
}

fn play g ref std.wgpu.Gpu, r Room, surface std.wgpu.Surface, input rchan sys.InputRecord = {
  var w = u32 0
  var h = u32 0
  var d = Depth { }
  print "worldtext: find EXIT. W/S A/D move, Q/E turn, Space opens the door.\n"
  loop {
    if w != g.window.width || h != g.window.height then {
      if w != 0 then {
        std.wgpu.textureview.release g d.view
        std.wgpu.texture.release g d.texture
      }
      w = g.window.width
      h = g.window.height
      eye.aspect = f32 w / f32 h
      d = depth g r w h
      std.wgpu.surface.configure g surface std.wgpu.SurfaceConfiguration { device = r.device, mode = std.wgpu.SdrSrgb, width = w, height = h, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT }
    }
    var more = true
    while more {
      select {
        recv input e => if e.kind == sys.Key && e.value != 0 then {
          if e.code == 1 then return
          if step e.code e.value then {
            print "worldtext: through the door\n"
            return
          }
        }
        default => more = false
      }
    }
    if let t = std.wgpu.tick g then {
      if t.drawable && w == g.window.width && h == g.window.height then {
        if open then eye.opening = clamp (eye.opening + 0.025) 0 1 else eye.opening = clamp (eye.opening - 0.025) 0 1
        let tex = std.wgpu.surface.getcurrenttexture g surface
        draw g r tex d false
        std.wgpu.surface.present g surface
        std.wgpu.texture.release g tex
      }
    } else std.wgpu.wake g
  }
}

fn clamp v f32, lo f32, hi f32 -> f32 = if v < lo then lo else if v > hi then hi else v

-- Sixteen headings give the controls and the shader the same camera basis.
fn sine h int -> f32 = {
  let q = h % 8
  let i = if q > 4 then 8 - q else q
  let value = if i == 0 then f32 0 else if i == 1 then 0.38268343 else if i == 2 then 0.70710678 else if i == 3 then 0.92387953 else 1
  if h % 16 >= 8 then -value else value
}

fn step code u32, value i32 -> bool = {
  if code == 19 then {
    eye = Camera { x = 0.9, z = 4, aspect = eye.aspect }
    heading = 0
    open = false
  }
  if code == 57 && value == 1 then open = !open
  if code == 16 then heading = (heading + 15) % 16
  if code == 18 then heading = (heading + 1) % 16
  eye.yaw = f32 heading * 0.39269908
  let side = if code == 30 then f32 (-0.25) else if code == 32 then 0.25 else 0
  let forward = if code == 17 then f32 0.25 else if code == 31 then -0.25 else 0
  let s = sine heading
  let c = sine (heading + 4)
  let x = clamp (eye.x + side * c + forward * s) (-3.8) 3.8
  let z = clamp (eye.z + side * s - forward * c) (-1) 7.5
  if z >= 0.65 || eye.opening > 0.98 && x > -1.85 && x < -0.15 then {
    eye.x = x
    eye.z = z
  }
  eye.z < 0
}

type Bounds = rec
  left int,
  right int,
  top int,
  bottom int,
  edge int,
  ink int

fn read g ref std.wgpu.Gpu, r Room, tex std.wgpu.Texture, m Mode, d Depth, reverse bool, buf std.wgpu.Buffer, bytes view byte -> Bounds = {
  draw g r tex d reverse
  let enc = std.wgpu.device.createcommandencoder g r.device
  std.wgpu.commandencoder.copytexturetobuffer g enc std.wgpu.TexelCopyTextureInfo { texture = tex } std.wgpu.TexelCopyBufferInfo { buf, 0, m.pitch, m.h } std.wgpu.Extent3D { m.w, m.h, 1 }
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g r.queue cmd
  assert std.wgpu.buffer.mapasync g buf std.wgpu.MAP_READ 0 (u64 m.pitch * u64 m.h) bytes
  std.wgpu.buffer.unmap g buf
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.commandencoder.release g enc
  var b = Bounds { left = int m.w, top = int m.h }
  for y in 0..int m.h {
    for x in 0..int m.w {
      let color = load u32 bytes (int m.pitch * y + 4 * x)
      if color == METAL && y == int m.h / 2 then b.edge = x
      if color == INK then {
        if x < b.left then b.left = x
        if x > b.right then b.right = x
        if y < b.top then b.top = y
        if y > b.bottom then b.bottom = y
        b.ink = b.ink + 1
      }
    }
  }
  print "worldtext: ink " b.left "," b.top ".." b.right "," b.bottom " pixels " b.ink " door edge " b.edge "\n"
  assert b.ink > 0
  b
}

fn proof g ref std.wgpu.Gpu, r Room, owner ref Owner = {
  let m = try displayinfo Mode owner.display
  assert m.pitch == 4 * m.w && m.pitch % 256 == 0
  let a = try displaymap owner.display 0
  let b = try displaymap owner.display 1
  let shown = frames Shown
  let extent = std.wgpu.Extent3D { m.w, m.h, 1 }
  let tex = std.wgpu.device.createtexture g r.device std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_BGRA8UNORM, std.wgpu.TEXTURE_COPY_SRC + std.wgpu.TEXTURE_RENDER_ATTACHMENT }
  let buf = std.wgpu.device.createbuffer g r.device std.wgpu.BufferDescriptor { u64 m.pitch * u64 m.h, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
  let d = depth g r m.w m.h
  eye.aspect = f32 m.w / f32 m.h
  eye.z = 6
  let far = read g r tex m d false buf a
  eye.x = -1.93
  eye.z = 2.83
  eye.yaw = 0.785398
  let oblique = read g r tex m d false buf a
  eye.x = 1.4
  eye.yaw = 0
  eye.z = 4
  let side = read g r tex m d false buf a
  eye.x = 0.9
  let front = read g r tex m d false buf a
  assert far.right - far.left < front.right - front.left && far.bottom - far.top < front.bottom - front.top
  assert oblique.right - oblique.left < front.right - front.left
  assert side.left < front.left && side.left - side.edge != front.left - front.edge
  let n = try displaypresent owner.display 0
  let first = try recv shown
  eye.opening = 0.52
  let half = read g r tex m d false buf b
  assert half.ink < front.ink
  var covered = false
  var exposed = false
  var empty = false
  for y in front.top..front.bottom + 1 {
    for x in front.left..front.right + 1 {
      let off = int m.pitch * y + 4 * x
      let before = load u32 a off
      let after = load u32 b off
      if !covered && before == INK && after == METAL then {
        print "worldtext: covered " x "," y " BGRA8 " after "\n"
        covered = true
      }
      if !exposed && before == INK && after == INK then {
        print "worldtext: exposed " x "," y " BGRA8 " after "\n"
        exposed = true
      }
      if !empty && before == BOARD && after == BOARD then {
        print "worldtext: empty " x "," y " BGRA8 " after "\n"
        empty = true
      }
    }
  }
  assert covered && exposed && empty
  let count = int m.pitch * int m.h
  let hash = sha256 b[0..count]
  let rev = read g r tex m d true buf b
  let reversed = sha256 b[0..count]
  for i in 0..32 { assert hash[i] == reversed[i] }
  let last = try displaypresent owner.display 1
  let second = try recv shown
  print "worldtext: depth in both draw orders, mask, occlusion and perspective passed in frames " first.frame " and " second.frame "\n"
}

const SHADER str = "struct Camera {\n    eye: vec4f,      // x, z, yaw, aspect\n    door: vec4f,     // fraction open\n};\n@group(0) @binding(0) var<uniform> camera: Camera;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Out {\n    @builtin(position) p: vec4f,\n    @location(0) uv: vec2f,\n    @location(1) @interpolate(flat) kind: u32,\n    @location(2) @interpolate(flat) glyph: u32,\n};\n@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) xy: vec2f,\n              @location(1) zw: vec2f, @location(2) hk: vec2f,\n              @location(3) glyph: vec2f) -> Out {\n    let uv = vec2f(select(0.,1.,i==1u || i==4u || i==5u),\n                   select(0.,1.,i==2u || i==3u || i==5u));\n    let k = u32(hk.y);\n    var world = vec3f(xy.x + uv.x*zw.y, xy.y - uv.y*hk.x, zw.x);\n    if k == 1u || k == 2u {\n        world = vec3f(xy.x + uv.x*zw.y, xy.y, zw.x + uv.y*hk.x);\n    }\n    if k == 3u {\n        world = vec3f(xy.x, xy.y - uv.y*hk.x, zw.x + uv.x*zw.y);\n    }\n    if k == 5u { world.x += camera.door.x * 2.; }\n    let d = world - vec3f(camera.eye.x, 1.5, camera.eye.y);\n    let s = sin(camera.eye.z);\n    let c = cos(camera.eye.z);\n    let z = d.x*s - d.z*c;\n    var o: Out;\n    o.p = vec4f((d.x*c+d.z*s)*1.5/camera.eye.w, d.y*1.5, z*1.001 - .10, z);\n    o.uv = uv;\n    o.kind = k;\n    o.glyph = u32(glyph.x);\n    return o;\n}\n@fragment fn fs(f: Out) -> @location(0) vec4f {\n    let dx = dpdx(f.uv);\n    let dy = dpdy(f.uv);\n    if f.kind == 6u {\n        let a = coverage(f.glyph, f.uv, dx, dy);\n        if a == 0. { discard; }\n        return vec4f(1.,.8,.4,1.) * a;\n    }\n    if f.kind == 5u {\n        let u = f.uv;\n        if u.x > .83 && u.x < .94 && u.y > .48 && u.y < .51 { return vec4f(.83,.81,.64,1.); }\n        if (u.y > .19 && u.y < .23) || (u.y > .25 && u.y < .26) { return vec4f(.45,.72,.65,1.); }\n        return vec4f(.125,.375,.375,1.);\n    }\n    if f.kind == 1u || f.kind == 2u {\n        let tile = fract(f.uv * vec2f(8.,12.));\n        let grout = select(1.,.67,tile.x < .02 || tile.y < .02);\n        return vec4f(vec3f(.24,.29,.29)*grout,1.);\n    }\n    if f.kind == 3u { return vec4f(.23,.28,.27,1.); }\n    if f.kind == 4u { return vec4f(.08,.15,.17,1.); }\n    return vec4f(.30,.35,.34,1.);\n}\n"
