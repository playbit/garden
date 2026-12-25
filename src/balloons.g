-- Three lanes keep the letters apart even as the balloons pass each other.
-- Each tap hits the last picture sent, before the next step of the animation.
type Balloon = rec
  x f32,
  y f32,
  radius f32,
  burst f32

type Pose = rec
  yaw f32,
  cy f32,
  roll f32,
  cr f32

type Knot = rec
  x f32,
  y f32,
  index u32,
  pad u32

type Sky = rec
  w f32,
  h f32,
  time f32,
  pad f32,
  letters arr 3 Balloon,
  poses arr 3 Pose,
  knots arr 3 Knot

fn main startup std.start.Grants = {
  use std.ui
  var grants = startup
  var w = ui.window (ref grants)
  alphabet ()
  let grant = ui.image.gpu (clone w.out)
  let sendframe, frames = channel Sky 1
  let ready, images = channel std.wgpu.shared.Shared 1
  let painter = spawn coro render grant frames ready
  var sky = Sky { }
  var last = monotime ()
  loop {
    if !ui.due () then {
      use std.scene
      let msg = try recv w.inbox
      if let kind = scene.kind msg then match kind {
        scene.MsgTouches => {
          let t = try decode scene.Touches msg
          for i in 0..scene.TOUCH_SLOTS {
            if t.began & u32 1 << u32 i != 0 then tap (ref sky) t.points[i].x t.points[i].y
          }
        }
        scene.MsgPointer => {
          let p = try decode scene.Pointer msg
          if p.what == scene.PointerDown && p.button == scene.BUTTON_LEFT then tap (ref sky) p.x p.y
        }
        _ => { }
      }
      ui.handle msg
      continue
    }
    if ui.winw < 1 || ui.winh < 1 then {
      ui.frame (ref w) { }
      continue
    }
    let now = monotime ()
    let dt = f32 ((now - last) / 1us) / 1000000
    last = now
    step (ref sky) (if dt < 0.1 then dt else 0.1)
    try send sendframe sky
    let image = try recv images
    ui.frame (ref w) {
      let _ = ui.press 1 { w = ui.FILL, h = ui.FILL, touch = true } {
        ui.image.show image ui.winw ui.winh
      }
    }
    ui.again ()
  }
  assert await painter
}

-- The same centreline drives inflation, the string and the tap target.
-- A new stroke starts with a disconnected point. Angles are in half turns.
type Point = rec
  x f32,
  y f32,
  tx f32,
  ty f32,
  r f32,
  first bool

type Glyph = rec
  points arr 80 Point,
  n int,
  knot Knot,
  mesh std.wgpu.Buffer,
  count u32

global glyphs arr 26 Glyph

fn point g ref Glyph, p Point = {
  g.points[g.n] = p
  g.n = g.n + 1
  if p.y + p.r > g.knot.y then {
    g.knot.x = p.x
    g.knot.y = p.y + p.r
  }
}

fn line g ref Glyph, x f32, y f32, x1 f32, y1 f32, r f32 = {
  let dx = x1 - x
  let dy = y1 - y
  let length = f32 (std.math.sqrt (float (dx * dx + dy * dy)))
  let steps = 1 + int (length * 8)
  for j in 0..steps + 1 {
    let t = f32 j / f32 steps
    point g Point { x + t * dx, y + t * dy, dx / length, dy / length, r, j == 0 }
  }
}

fn arc g ref Glyph, x f32, y f32, w f32, h f32, a f32, b f32, r f32 = {
  let steps = 1 + int ((b - a) * 22)
  for j in 0..steps + 1 {
    let sn, cs = std.math.sincos (std.math.PI * (float a + float (b - a) * float j / float steps))
    let tx = -w * f32 sn
    let ty = h * f32 cs
    let len = f32 (std.math.sqrt (float (tx * tx + ty * ty)))
    point g Point { x + w * f32 cs, y + h * f32 sn, tx / len, ty / len, r, j == 0 }
  }
}

-- Lay out each letter around the origin, with the baseline at 0.85.
-- Indices run from A (0) to Z (25).
fn alphabet = {
  for i in 0..26 {
    let g = ref glyphs[i]
    g.knot.index = u32 i
    match i {
      0 => {
        line g (-0.46) 0.32 0.46 0.32 0.19
        line g (-0.67) 0.855 0 (-0.855) 0.236
        line g 0.67 0.855 0 (-0.855) 0.236
      }
      1 => {
        arc g (-0.43) (-0.43) 0.91 0.43 (-0.5) 0.5 0.22
        arc g (-0.43) 0.43 0.99 0.43 (-0.5) 0.5 0.22
        line g (-0.50) (-0.85) (-0.50) 0.85 0.25
      }
      2 => arc g 0.104 0 0.802 0.802 0.25 1.75 0.282
      3 => {
        arc g (-0.46) 0 1.09 0.85 (-0.5) 0.5 0.244
        line g (-0.52) (-0.85) (-0.52) 0.85 0.254
      }
      4 | 5 => {
        line g (-0.53) (-0.85) 0.55 (-0.85) 0.225
        line g (-0.53) (-0.03) 0.33 (-0.03) 0.213
        if i == 4 then line g (-0.53) 0.85 0.55 0.85 0.225
        line g (-0.53) (-0.85) (-0.53) 0.85 0.24
      }
      6 => {
        arc g 0 0 0.698 0.85 0.24 1.73 0.235
        line g 0.55 0.56 0.55 0.09 0.224
        line g 0.55 0.09 0.09 0.09 0.196
      }
      7 => {
        line g (-0.56) 0 0.56 0 0.216
        line g (-0.56) (-0.85) (-0.56) 0.85 0.24
        line g 0.56 (-0.85) 0.56 0.85 0.24
      }
      8 => {
        line g (-0.43) (-0.85) 0.43 (-0.85) 0.221
        line g (-0.43) 0.85 0.43 0.85 0.221
        line g 0 (-0.85) 0 0.85 0.24
      }
      9 => {
        line g (-0.19) (-0.85) 0.67 (-0.85) 0.215
        line g 0.35 (-0.85) 0.35 0.38 0.24
        arc g (-0.13) 0.38 0.48 0.47 0 1 0.239
      }
      10 => {
        line g (-0.21) (-0.07) 0.59 0.85 0.225
        line g (-0.53) 0.16 0.55 (-0.85) 0.225
        line g (-0.53) (-0.85) (-0.53) 0.85 0.24
      }
      11 => {
        line g (-0.5) 0.85 0.56 0.85 0.235
        line g (-0.5) (-0.85) (-0.5) 0.85 0.25
      }
      12 => {
        line g (-0.67) (-0.85) 0 0.17 0.197
        line g 0.67 (-0.85) 0 0.17 0.197
        line g (-0.67) (-0.85) (-0.7) 0.85 0.21
        line g 0.67 (-0.85) 0.7 0.85 0.21
      }
      13 => {
        line g (-0.59) (-0.85) 0.59 0.85 0.211
        line g (-0.59) (-0.85) (-0.59) 0.85 0.22
        line g 0.59 (-0.85) 0.59 0.85 0.22
      }
      14 | 16 => {
        arc g 0 0 0.665 0.85 0 2 0.241
        if i == 16 then line g 0.19 0.44 0.69 0.95 0.198
      }
      15 | 17 => {
        if i == 17 then line g (-0.12) 0.08 0.595 0.85 0.222
        arc g (-0.44) (-0.36) 0.99 0.49 (-0.5) 0.5 0.234
        line g (-0.5) (-0.85) (-0.5) 0.85 0.244
      }
      18 => {
        arc g 0 (-0.43) 0.55 0.43 0.5 1.79 0.223
        arc g 0 0.43 0.58 0.43 (-0.5) 0.81 0.226
      }
      19 => {
        line g 0 (-0.85) 0 0.85 0.245
        line g (-0.65) (-0.85) 0.65 (-0.85) 0.238
      }
      20 => {
        line g (-0.57) (-0.85) (-0.57) 0.28 0.24
        line g 0.57 (-0.85) 0.57 0.28 0.24
        arc g 0 0.28 0.57 0.57 0 1 0.241
      }
      21 => {
        line g (-0.64) (-0.85) 0 0.85 0.232
        line g 0.64 (-0.85) 0 0.85 0.232
      }
      22 => {
        line g (-0.76) (-0.85) (-0.41) 0.85 0.184
        line g (-0.41) 0.85 0 (-0.27) 0.175
        line g 0 (-0.27) 0.41 0.85 0.175
        line g 0.41 0.85 0.76 (-0.85) 0.184
      }
      23 => {
        line g (-0.59) (-0.85) 0.59 0.85 0.235
        line g 0.59 (-0.85) (-0.59) 0.85 0.24
      }
      24 => {
        line g 0 0.10 0 0.85 0.241
        line g (-0.63) (-0.85) 0 0.1 0.232
        line g 0.63 (-0.85) 0 0.1 0.232
      }
      25 => {
        line g (-0.58) (-0.85) 0.58 (-0.85) 0.226
        line g (-0.58) 0.85 0.58 0.85 0.226
        line g 0.58 (-0.85) (-0.58) 0.85 0.214
      }
      _ => panic "balloons: unknown letter"
    }
    g.knot.y = g.knot.y - 0.065
  }
}

-- Keep cycling even if one lane gets tapped over and over. Skip
-- letters still floating in either of the other two lanes.
global nextletter int

fn replaceletter sky ref Sky, lane int = {
  while sky.h != 0 && (u32 nextletter == sky.knots[(lane + 1) % 3].index || u32 nextletter == sky.knots[(lane + 2) % 3].index) {
    nextletter = (nextletter + 1) % 26
  }
  sky.knots[lane] = glyphs[nextletter].knot
  nextletter = (nextletter + 1) % 26
}

-- Hit the projected centreline with a little room for a fingertip.
fn hit g ref Glyph, x f32, y f32 -> bool = {
  for i in 1..g.n {
    let p = g.points[i]
    if p.first then continue
    let q = g.points[i - 1]
    let dx = p.x - q.x
    let dy = p.y - q.y
    let u = x - q.x
    let v = y - q.y
    let t = std.paint.high 0 (std.paint.low 1 ((u * dx + v * dy) / (dx * dx + dy * dy)))
    let a = u - t * dx
    let b = v - t * dy
    let r = p.r + 0.115
    if a * a + b * b < r * r then return true
  }
  false
}

fn tap sky ref Sky, x f32, y f32 = {
  for i in 0..3 {
    let b = ref sky.letters[i]
    if b.burst > 0 || b.radius == 0 then continue
    let a = sky.poses[i]
    let dx = (x - b.x) / b.radius
    let dy = (y - b.y) / b.radius
    if hit (ref glyphs[int sky.knots[i].index]) ((dx * a.cr + dy * a.roll) / a.cy) (dy * a.cr - dx * a.roll) then {
      b.burst = 0.001
      return
    }
  }
}

fn step sky ref Sky, dt f32 = {
  let w = f32 std.ui.winw
  let h = f32 std.ui.winh
  let r = if w * 0.14 < h * 0.186 then w * 0.14 else h * 0.186
  sky.time = sky.time + dt
  if sky.time >= 60 then sky.time = sky.time - 60
  for i in 0..3 {
    use std.math
    let b = ref sky.letters[i]
    if sky.h == 0 then {
      replaceletter sky i
      b.y = h * (if i == 0 then 0.52 else if i == 1 then 0.32 else 0.66)
    } else {
      b.x = b.x * w / sky.w
      b.y = b.y * h / sky.h
    }
    b.radius = r
    if b.burst > 0 then {
      b.burst = b.burst + dt * 1.45
      if b.burst < 1 then continue
      b.burst = 0
      replaceletter sky i
      b.y = h + 1.2 * r
    }
    let sway, _ = math.sincos (math.PI * (float sky.time * float (8 + i) / 30 + float i * 0.7))
    let twist, tilt = math.sincos (math.PI * (float sky.time * float (6 + i) / 30 + float i * 0.61))
    let sy, cy = math.sincos (0.38 * twist)
    let sr, cr = math.sincos (0.13 * tilt)
    sky.poses[i] = Pose { f32 sy, f32 cy, f32 sr, f32 cr }
    b.x = w * (f32 i + 0.5) / 3 + f32 sway * r * 0.15
    b.y = b.y - dt * (h + 4 * r) / (13 + f32 i)
    if b.y < -2.75 * r then {
      replaceletter sky i
      b.y = h + 1.2 * r
    }
  }
  sky.w = w
  sky.h = h
}

fn render service std.wgpu.Grant, frames rchan Sky, ready wchan std.wgpu.shared.Shared = {
  var grant = service
  if let tx = grant.tx then if let rx = grant.rx then std.wgpu.connect tx rx false { g =>
    play g (clone frames) (clone ready)
  }
  panic "balloons: the window needs a GPU stream"
}

-- Sweep a ring around each stroke. At either end four more rings
-- round the tube over to a pole. Each vertex carries a position,
-- padding, a normal and a distance along the foil.
type Vertex = rec
  x f32,
  y f32,
  z f32,
  pad f32,
  nx f32,
  ny f32,
  nz f32,
  along f32

-- At most 96 ring intervals of 16 quads per glyph. Reuse the
-- staging array while uploading the separate vertex buffers.
global vertices arr 9216 Vertex

fn inflate glyph ref Glyph -> u32 = {
  var count = 0
  var prev = arr 16 Vertex
  for j in 0..glyph.n {
    let p = glyph.points[j]
    let last = j + 1 == glyph.n || glyph.points[j + 1].first
    let start = if p.first then -4 else 0
    let end = if last then 5 else 1
    for i in start..end {
      use std.math
      let cap, span = math.sincos (float i * math.PI / 8)
      var next = arr 16 Vertex
      for k in 0..16 {
        let z, side = math.sincos (float k * math.PI / 8)
        let nx = p.tx * f32 cap - p.ty * f32 (side * span)
        let ny = p.ty * f32 cap + p.tx * f32 (side * span)
        let nz = f32 (z * span)
        let along = f32 (j + i) * 0.14
        let dent, ripple = math.sincos (float (along * 9 + p.x * 5 + p.y * 7 + nz * 3))
        let r = p.r * (1 + f32 dent * 0.022)
        let lip = if k % 8 == 0 then 1 + f32 span * 0.027 else 1
        next[k] = Vertex { p.x + nx * r * lip, p.y + ny * r * lip, nz * r * 0.87, 0, nx + f32 ripple * 0.043, ny + f32 dent * 0.032, nz / 0.87, along }
      }
      if !p.first || i > start then for k in 0..16 {
        let m = (k + 1) % 16
        vertices[count] = prev[k]
        vertices[count + 1] = next[k]
        vertices[count + 2] = next[m]
        vertices[count + 3] = prev[k]
        vertices[count + 4] = next[m]
        vertices[count + 5] = prev[m]
        count = count + 6
      }
      prev = next
    }
  }
  u32 count
}

-- Keep coordinates in window units even when zooming out makes
-- a full-resolution RGBA16F canvas larger than the scene allows.
fn play g ref std.wgpu.Gpu, frames rchan Sky, ready wchan std.wgpu.shared.Shared = {
  use std.wgpu std.wgpu.device
  let adapter = try wgpu.requestadapter g
  let dev = try wgpu.adapter.requestdevice g adapter
  let queue = device.getqueue g dev
  let shader = device.createshadermodule g dev SHADER
  let uniform = device.createbuffer g dev wgpu.BufferDescriptor { 160, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  for i in 0..26 {
    let glyph = ref glyphs[i]
    glyph.count = inflate glyph
    let size = u64 glyph.count * 32
    glyph.mesh = device.createbuffer g dev wgpu.BufferDescriptor { size, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST }
    let bytes = encode vertices
    wgpu.queue.writebuffer g queue glyph.mesh 0 bytes[0..int size]
  }
  var buffers = arr 1 wgpu.VertexBufferLayout
  buffers[0] = wgpu.VertexBufferLayout { 32, wgpu.STEP_VERTEX, 2 }
  var attributes = arr 2 wgpu.VertexAttribute
  attributes[0] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 0, 0 }
  attributes[1] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X4, 16, 1 }
  var targets = arr 1 wgpu.ColorTargetState
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  targets[0] = wgpu.ColorTargetState { wgpu.FORMAT_RGBA16FLOAT, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } }
  var desc = wgpu.RenderPipelineDescriptor { vertex = shader, fragment = shader, depth = Some wgpu.DepthState { wgpu.FORMAT_DEPTH24PLUS, false, wgpu.COMPARE_LESS } }
  let pipe = device.createrenderpipeline g dev desc "vs" buffers[0..0] attributes[0..0] "fs" targets[0..1]
  var entries = arr 1 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 160 }
  let group = device.createbindgroup g dev (wgpu.render_pipeline.getbindgrouplayout g pipe 0) entries[0..1]
  targets[0] = wgpu.ColorTargetState { format = wgpu.FORMAT_RGBA16FLOAT, writemask = wgpu.COLOR_WRITE_ALL }
  desc.depth = Some wgpu.DepthState { wgpu.FORMAT_DEPTH24PLUS, true, wgpu.COMPARE_LESS }
  let foil = device.createrenderpipeline g dev desc "inflate" buffers attributes "silver" targets
  let lighting = device.createbindgroup g dev (wgpu.render_pipeline.getbindgrouplayout g foil 0) entries
  var depth = wgpu.Texture { }
  var z = wgpu.TextureView { }
  var image = wgpu.shared.Shared { }
  var target = wgpu.TextureView { }
  for sky in frames {
    use std.wgpu.render_pass std.scene
    select {
      recv g.rx note => wgpu.heard g (try note)
      default => { }
    }
    select {
      recv g.events message => {
        wgpu.say (try message)
        exit 1
      }
      default => { }
    }
    var width = int sky.w
    var height = int sky.h
    while width > int scene.TEXTURE_SIDE_MAX || height > int scene.TEXTURE_SIDE_MAX || width * height > scene.TEXTURE_SIZE_MAX / 8 {
      width = (width + 1) / 2
      height = (height + 1) / 2
    }
    if int image.width != width || int image.height != height then {
      if image.width != 0 then {
        wgpu.texture_view.release g z
        wgpu.texture.release g depth
        wgpu.texture_view.release g target
        wgpu.texture.release g image.texture
      }
      image = wgpu.shared.make g dev (u32 width) (u32 height)
      target = wgpu.texture.createview g image.texture
      depth = device.createtexture g dev wgpu.TextureDescriptor { wgpu.Extent3D { image.width, image.height, 1 }, wgpu.FORMAT_DEPTH24PLUS, wgpu.TEXTURE_RENDER_ATTACHMENT }
      z = wgpu.texture.createview g depth
    }
    wgpu.queue.writebuffer g queue uniform 0 (encode sky)
    let encoder = device.createcommandencoder g dev
    var attachments = arr 1 wgpu.RenderPassColorAttachment
    attachments[0] = wgpu.RenderPassColorAttachment { target, wgpu.Color { }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
    let pass = wgpu.command_encoder.renderpass g encoder attachments (Some wgpu.DepthAttachment { z, wgpu.LOAD_CLEAR, wgpu.STORE_DISCARD, 1 })
    render_pass.setpipeline g pass pipe
    render_pass.setbindgroup g pass 0 group
    let popping = sky.letters[0].burst > 0 || sky.letters[1].burst > 0 || sky.letters[2].burst > 0
    render_pass.draw g pass 6 (if popping then 40 else 4) 0 0
    render_pass.setpipeline g pass foil
    render_pass.setbindgroup g pass 0 lighting
    for lane in 0..3 {
      if sky.letters[lane].burst > 0 then continue
      let glyph = ref glyphs[int sky.knots[lane].index]
      render_pass.setvertexbuffer g pass 0 glyph.mesh 0 (u64 glyph.count * 32)
      render_pass.draw g pass glyph.count 1 0 (u32 lane)
    }
    render_pass.end g pass
    let commands = wgpu.command_encoder.finish g encoder
    wgpu.queue.submit g queue commands
    wgpu.command_buffer.release g commands
    render_pass.release g pass
    wgpu.command_encoder.release g encoder
    wgpu.shared.present g image
    try send ready image
  }
}

const SHADER str = blob "ATBwHJ6gs6xGYPNvXs2s8hnH4RmkNLtz59tM9yMKtzth"
