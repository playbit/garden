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
  gpurecv opt rchan std.wgpu.Note,
  clipboardgrant opt rchan std.clipboard.Grant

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
  let _, boot = endpoint Boot
  var dm = try recv boot
  assert dm.kind == u32 sys.BootDisplay
  if let d = dm.display then {
    var owner = Owner { d }
    let im = try recv boot
    assert im.kind == u32 sys.BootInput
    assert im.input
    let input = std.input.events sys.InputRecord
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
  use std.wgpu std.wgpu.device std.text.truetype std.outline
  let adapter = try wgpu.requestadapter g
  let dev = try wgpu.adapter.requestdevice g adapter
  let q = device.getqueue g dev
  let module = outline.gpu.module g dev SHADER
  var buffers = arr 1 wgpu.VertexBufferLayout
  buffers[0] = wgpu.VertexBufferLayout { 32, wgpu.STEP_INSTANCE, 4 }
  var attrs = arr 4 wgpu.VertexAttribute
  for i in 0..4 { attrs[i] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X2, u64 (i * 8), u32 i } }
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var colors = arr 1 wgpu.ColorTargetState
  colors[0] = wgpu.ColorTargetState { format = wgpu.FORMAT_BGRA8UNORM, writemask = wgpu.COLOR_WRITE_ALL, blend = wgpu.BlendState { over, over } }
  let pipe = device.createrenderpipeline g dev { vertex = module, fragment = module, topology = wgpu.TOPOLOGY_TRIANGLE_LIST, depth = Some wgpu.DepthState { wgpu.FORMAT_DEPTH24PLUS, true, wgpu.COMPARE_LESS } } "vs" buffers attrs "fs" colors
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
  let font = std.text.inter.FONT
  let face = try truetype.open font
  var atlas = arr 16384 byte
  var end = 0
  var pen = 0
  let unit = f32 0.00032
  for i in 0..4 {
    let id = try truetype.glyph font face (u32 "EXIT"[i])
    var path = try truetype.path font face id 0
    let prepared = try outline.prepare path atlas end
    let b = prepared.bounds
    panels[int GLYPHS + i] = Panel { x = 0.18 + (f32 pen + b.x) * unit, y = 1.25 - b.y * unit, z = 0.04, w = b.w * unit, h = b.h * unit, material = 6, glyph = f32 prepared.first }
    end = prepared.end
    pen = pen + truetype.advance font face id
  }
  let height = (end + outline.WIDTH - 1) / outline.WIDTH
  let extent = wgpu.Extent3D { u32 outline.WIDTH, u32 height, 1 }
  let tex = device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g q { texture = tex } atlas[0..height * outline.WIDTH * 4] wgpu.TexelCopyBufferLayout { 0, extent.width * 4 } extent
  let uniform = device.createbuffer g dev wgpu.BufferDescriptor { 32, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  let mesh = device.createbuffer g dev wgpu.BufferDescriptor { u64 COUNT * 32, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST }
  wgpu.queue.writebuffer g q mesh 0 (encode panels)
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 32 }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = wgpu.texture.createview g tex }
  let layout = wgpu.render_pipeline.getbindgrouplayout g pipe 0
  Room { dev, q, pipe, uniform, mesh, device.createbindgroup g dev layout entries }
}

fn depth g ref std.wgpu.Gpu, room Room, w u32, h u32 -> Depth = {
  use std.wgpu
  let tex = wgpu.device.createtexture g room.device wgpu.TextureDescriptor { wgpu.Extent3D { w, h, 1 }, wgpu.FORMAT_DEPTH24PLUS, wgpu.TEXTURE_RENDER_ATTACHMENT }
  Depth { tex, wgpu.texture.createview g tex }
}

fn draw g ref std.wgpu.Gpu, r Room, color std.wgpu.Texture, d Depth, reverse bool = {
  use std.wgpu std.wgpu.render_pass
  wgpu.queue.writebuffer g r.queue r.uniform 0 (encode eye)
  let view = wgpu.texture.createview g color
  let enc = wgpu.device.createcommandencoder g r.device
  var colors = arr 1 wgpu.RenderPassColorAttachment
  colors[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 0.06, 0.10, 0.10, 1 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.renderpass g enc colors (Some wgpu.DepthAttachment { d.view, wgpu.LOAD_CLEAR, wgpu.STORE_STORE, 1 })
  render_pass.setpipeline g pass r.pipeline
  render_pass.setbindgroup g pass 0 r.group
  render_pass.setvertexbuffer g pass 0 r.mesh 0 (u64 COUNT * 32)
  render_pass.draw g pass 6 DOOR 0 0
  if reverse then render_pass.draw g pass 6 1 0 DOOR
  render_pass.draw g pass 6 4 0 GLYPHS
  if !reverse then render_pass.draw g pass 6 1 0 DOOR
  render_pass.end g pass
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g r.queue cmd
  wgpu.command_buffer.release g cmd
  render_pass.release g pass
  wgpu.command_encoder.release g enc
  wgpu.texture_view.release g view
}

fn play g ref std.wgpu.Gpu, r Room, surface std.wgpu.Surface, input rchan sys.InputRecord = {
  var w = u32 0
  var h = u32 0
  var d = Depth { }
  print "world_text: find EXIT. W/S A/D move, Q/E turn, Space opens the door.\n"
  loop {
    use std.wgpu
    if w != g.window.width || h != g.window.height then {
      if w != 0 then {
        wgpu.texture_view.release g d.view
        wgpu.texture.release g d.texture
      }
      w = g.window.width
      h = g.window.height
      eye.aspect = f32 w / f32 h
      d = depth g r w h
      wgpu.surface.configure g surface { device = r.device, mode = wgpu.SdrSrgb, width = w, height = h, usage = wgpu.TEXTURE_RENDER_ATTACHMENT }
    }
    var more = true
    while more {
      select {
        recv input event => {
          let e = try event
          if e.kind == sys.Key && e.value != 0 then {
            if e.logical == std.scene.KEY_NAMED + 1 then return
            if step e.logical e.value then {
              print "world_text: through the door\n"
              return
            }
          }
        }
        default => more = false
      }
    }
    if let t = wgpu.tick g then {
      if t.drawable && w == g.window.width && h == g.window.height then {
        if open then eye.opening = clamp (eye.opening + 0.025) 0 1 else eye.opening = clamp (eye.opening - 0.025) 0 1
        let tex = wgpu.surface.getcurrenttexture g surface
        draw g r tex d false
        wgpu.surface.present g surface
        wgpu.texture.release g tex
      }
    } else wgpu.wake g
  }
}

fn clamp v f32, lo f32, hi f32 -> f32 = if v < lo then lo else if v > hi then hi else v

-- Sixteen headings give the controls and the shader the same camera basis.
fn sine h int -> f32 = {
  let q = h % 8
  let i = if q > 4 then 8 - q else q
  let value = match i {
    0 => f32 0
    1 => 0.38268343
    2 => 0.70710678
    3 => 0.92387953
    _ => 1
  }
  if h % 16 >= 8 then -value else value
}

fn step code u32, value i32 -> bool = {
  if code == 114 then {
    eye = Camera { x = 0.9, z = 4, aspect = eye.aspect }
    heading = 0
    open = false
  }
  if code == 32 && value == 1 then open = !open
  if code == 113 then heading = (heading + 15) % 16
  if code == 101 then heading = (heading + 1) % 16
  eye.yaw = f32 heading * 0.39269908
  let side = if code == 97 then f32 (-0.25) else if code == 100 then 0.25 else 0
  let forward = if code == 119 then f32 0.25 else if code == 115 then -0.25 else 0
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
  use std.wgpu
  draw g r tex d reverse
  let enc = wgpu.device.createcommandencoder g r.device
  wgpu.command_encoder.copytexturetobuffer g enc { texture = tex } wgpu.TexelCopyBufferInfo { buf, 0, m.pitch, m.h } wgpu.Extent3D { m.w, m.h, 1 }
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g r.queue cmd
  assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 (u64 m.pitch * u64 m.h) bytes
  wgpu.buffer.unmap g buf
  wgpu.command_buffer.release g cmd
  wgpu.command_encoder.release g enc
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
  print "world_text: ink " b.left "," b.top ".." b.right "," b.bottom " pixels " b.ink " door edge " b.edge "\n"
  assert b.ink > 0
  b
}

fn proof g ref std.wgpu.Gpu, r Room, owner ref Owner = {
  use std.wgpu std.display
  let m = try display.info Mode owner.display
  assert m.pitch == 4 * m.w && m.pitch % 256 == 0
  let a = try display.map owner.display 0
  let b = try display.map owner.display 1
  let shown = display.frames Shown
  let extent = wgpu.Extent3D { m.w, m.h, 1 }
  let tex = wgpu.device.createtexture g r.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_BGRA8UNORM, wgpu.TEXTURE_COPY_SRC + wgpu.TEXTURE_RENDER_ATTACHMENT }
  let buf = wgpu.device.createbuffer g r.device wgpu.BufferDescriptor { u64 m.pitch * u64 m.h, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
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
  try display.present owner.display 0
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
        print "world_text: covered " x "," y " BGRA8 " after "\n"
        covered = true
      }
      if !exposed && before == INK && after == INK then {
        print "world_text: exposed " x "," y " BGRA8 " after "\n"
        exposed = true
      }
      if !empty && before == BOARD && after == BOARD then {
        print "world_text: empty " x "," y " BGRA8 " after "\n"
        empty = true
      }
    }
  }
  assert covered && exposed && empty
  let count = int m.pitch * int m.h
  let hash = sha256 b[0..count]
  read g r tex m d true buf b
  let reversed = sha256 b[0..count]
  for i in 0..32 { assert hash[i] == reversed[i] }
  try display.present owner.display 1
  let second = try recv shown
  print "world_text: depth in both draw orders, mask, occlusion and perspective passed in frames " first.frame " and " second.frame "\n"
}

const SHADER str = "struct Camera {\n    eye: vec4f,      // x, z, yaw, aspect\n    door: vec4f,     // fraction open\n};\n@group(0) @binding(0) var<uniform> camera: Camera;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Out {\n    @builtin(position) p: vec4f,\n    @location(0) uv: vec2f,\n    @location(1) @interpolate(flat) kind: u32,\n    @location(2) @interpolate(flat) glyph: u32,\n};\n@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) xy: vec2f,\n              @location(1) zw: vec2f, @location(2) hk: vec2f,\n              @location(3) glyph: vec2f) -> Out {\n    let uv = vec2f(select(0.,1.,i==1u || i==4u || i==5u),\n                   select(0.,1.,i==2u || i==3u || i==5u));\n    let k = u32(hk.y);\n    var world = vec3f(xy.x + uv.x*zw.y, xy.y - uv.y*hk.x, zw.x);\n    if k == 1u || k == 2u {\n        world = vec3f(xy.x + uv.x*zw.y, xy.y, zw.x + uv.y*hk.x);\n    }\n    if k == 3u {\n        world = vec3f(xy.x, xy.y - uv.y*hk.x, zw.x + uv.x*zw.y);\n    }\n    if k == 5u { world.x += camera.door.x * 2.; }\n    let d = world - vec3f(camera.eye.x, 1.5, camera.eye.y);\n    let s = sin(camera.eye.z);\n    let c = cos(camera.eye.z);\n    let z = d.x*s - d.z*c;\n    var o: Out;\n    o.p = vec4f((d.x*c+d.z*s)*1.5/camera.eye.w, d.y*1.5, z*1.001 - .10, z);\n    o.uv = uv;\n    o.kind = k;\n    o.glyph = u32(glyph.x);\n    return o;\n}\n@fragment fn fs(f: Out) -> @location(0) vec4f {\n    let dx = dpdx(f.uv);\n    let dy = dpdy(f.uv);\n    if f.kind == 6u {\n        let a = coverage(f.glyph, f.uv, dx, dy);\n        if a == 0. { discard; }\n        return vec4f(1.,.8,.4,1.) * a;\n    }\n    if f.kind == 5u {\n        let u = f.uv;\n        if u.x > .83 && u.x < .94 && u.y > .48 && u.y < .51 { return vec4f(.83,.81,.64,1.); }\n        if (u.y > .19 && u.y < .23) || (u.y > .25 && u.y < .26) { return vec4f(.45,.72,.65,1.); }\n        return vec4f(.125,.375,.375,1.);\n    }\n    if f.kind == 1u || f.kind == 2u {\n        let tile = fract(f.uv * vec2f(8.,12.));\n        let grout = select(1.,.67,tile.x < .02 || tile.y < .02);\n        return vec4f(vec3f(.24,.29,.29)*grout,1.);\n    }\n    if f.kind == 3u { return vec4f(.23,.28,.27,1.); }\n    if f.kind == 4u { return vec4f(.08,.15,.17,1.); }\n    return vec4f(.30,.35,.34,1.);\n}\n"
