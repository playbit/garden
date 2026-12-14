-- A moving Inter specimen. See docs/running.md for the window and benchmark.
const WORD str = "Waveform"

const DETAIL str = "AV -> x́́ ½"

-- 65 real Inter instances include both ends of wght. A glyph's coordinates,
-- advance and outline always come from the same instance.
const STEPS int = 65

-- 16 tiles, each with 40 headline letters and 44 detail runs of seven ink glyphs.
const CAPACITY int = 16 * (40 + 44 * 7)

type Mesh = rec
  x f32,
  y f32,
  w f32,
  h f32,
  first f32,
  ink f32

type Screen = rec
  w f32,
  h f32,
  phase f32,
  pad f32

type Renderer = rec
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  pipeline std.wgpu.RenderPipeline,
  screen std.wgpu.Buffer,
  mesh std.wgpu.Buffer,
  group std.wgpu.BindGroup

type Owner = rec display cap Display

global coords arr STEPS int
global outlines arr STEPS arr std.text.inter.GLYPHS std.outline.Prepared
global quads arr CAPACITY Mesh
global count int

fn main = {
  let _, boot = endpoint std.scene.host.Boot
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
        let r = start g
        if let s = surface then live g r s (clone input) else bench g r owner
      } else panic "missing GPU receive endpoint"
    } else panic "missing GPU send endpoint"
  } else panic "missing Display"
}

fn start g ref std.wgpu.Gpu -> Renderer = {
  use std.wgpu std.wgpu.device
  let adapter = try wgpu.requestadapter g
  assert adapter.backend != wgpu.BACKEND_NULL
  let dev = try wgpu.adapter.requestdevice g adapter
  let q = device.getqueue g dev
  let module = std.outline.gpu.module g dev SHADER
  var layouts = arr 1 wgpu.VertexBufferLayout
  layouts[0] = wgpu.VertexBufferLayout { 24, wgpu.STEP_INSTANCE, 3 }
  var attrs = arr 3 wgpu.VertexAttribute
  for i in 0..3 { attrs[i] = wgpu.VertexAttribute { wgpu.VERTEX_FLOAT32X2, u64 (i * 8), u32 i } }
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var colors = arr 1 wgpu.ColorTargetState
  colors[0] = wgpu.ColorTargetState { format = wgpu.FORMAT_BGRA8UNORM, writemask = wgpu.COLOR_WRITE_ALL, blend = wgpu.BlendState { over, over } }
  let pipe = device.createrenderpipeline g dev { vertex = module, fragment = module, topology = wgpu.TOPOLOGY_TRIANGLE_LIST } "vs" layouts attrs "fs" colors
  let screen = device.createbuffer g dev wgpu.BufferDescriptor { 16, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  let mesh = device.createbuffer g dev wgpu.BufferDescriptor { u64 CAPACITY * 24, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST }
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = screen, size = 16 }
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = atlas g dev q }
  let layout = wgpu.render_pipeline.getbindgrouplayout g pipe 0
  Renderer { dev, q, pipe, screen, mesh, device.createbindgroup g dev layout entries }
}

fn atlas g ref std.wgpu.Gpu, dev std.wgpu.Device, q std.wgpu.Queue -> std.wgpu.TextureView = {
  use std.wgpu std.outline
  assert wgpu.queue.onsubmittedworkdone g q
  let t = cpuTicks ()
  let mem = try memcreate 2097152
  let words = try map mem
  var end = 0
  std.text.fontinit ()
  for i in 0..STEPS {
    coords[i] = std.text.variation.coord (100 + (800 * i + (STEPS - 1) / 2) / (STEPS - 1))
    for j in 0..WORD.len { cache WORD[j..j + 1] i words (ref end) }
    cache DETAIL i words (ref end)
  }
  let rows = (end + outline.WIDTH - 1) / outline.WIDTH
  let extent = wgpu.Extent3D { u32 outline.WIDTH, u32 rows, 1 }
  let tex = wgpu.device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  let size = rows * outline.WIDTH * 4
  wgpu.queue.writetexture g q { texture = tex } words[0..size] wgpu.TexelCopyBufferLayout { 0, extent.width * 4 } extent
  assert wgpu.queue.onsubmittedworkdone g q
  print "text_wave: prepared " STEPS " weights and uploaded " size " atlas bytes in " ((cpuTicks () - t) * 1000 / cpuHz ()) " ms\n"
  wgpu.texture.createview g tex
}

fn cache text str, step int, words view byte, end ref int = {
  let run = std.text.shape text coords[step]
  for glyph in run.glyphs {
    if glyph.invisible != 0 || outlines[step][glyph.id].end != 0 then continue
    var path = try std.text.truetype.path std.text.inter.FONT std.text.face glyph.id run.coord
    if path.curves.len == 0 then continue
    let p = try std.outline.prepare path words (copy end)
    outlines[step][glyph.id] = p
    end = p.end
  }
}

-- A smooth periodic wave in turns, with its crest at 1/4 and trough at 3/4.
fn weight turns f32 -> int = {
  let x = (turns - f32 (int turns)) * 2 - 1
  let y = -4 * x * (1 - (if x < 0 then -x else x))
  int ((1 + y) * f32 (STEPS - 1) * 0.5 + 0.5)
}

-- Shape the complete same-weight span, including the zero-advance marks.
-- The prepared texture can be shared across every size, angle and repetition.
fn span text str, step int, x f32, y f32, em f32, ink f32 -> f32 = {
  let run = std.text.shape text coords[step]
  let scale = em / f32 std.text.face.units
  for glyph in run.glyphs {
    let p = outlines[step][glyph.id]
    if glyph.invisible != 0 || p.end == 0 then continue
    let b = p.bounds
    quads[count] = Mesh { x + (f32 (glyph.pen + glyph.dx) + b.x) * scale, y + (b.y - f32 glyph.dy) * scale, b.w * scale, b.h * scale, f32 p.first, ink }
    count = count + 1
  }
  f32 run.advance * scale
}

fn specimen phase f32 = {
  for row in 0..5 {
    let baseline = f32 ((row - 2) * 144 + 55)
    let first = count
    var x = f32 0
    let ink = if row == 2 then f32 0 else if row % 2 == 1 then 1 else 2
    for j in 0..WORD.len {
      let step = weight (phase + f32 j * 0.105 + f32 row * 0.16)
      x = x + span WORD[j..j + 1] step x baseline 150 ink
    }
    for j in first..count { quads[j].x = quads[j].x - x * 0.5 }
    if row == 4 then continue
    for j in 0..11 {
      let step = weight (phase + f32 j * 0.09 + f32 row * 0.19)
      span DETAIL step (f32 ((j - 5) * 105 - 44)) (baseline + 25) 16 3
    }
  }
}

-- The dense setting runs the same shaper at sixteen independent phases.
fn layout phase f32, grid int = {
  count = 0
  for tile in 0..grid * grid {
    let first = count
    specimen (phase + f32 tile / f32 (grid * grid))
    if grid == 1 then continue
    let x = (f32 (tile % grid) + 0.5 - f32 grid * 0.5) * 1200
    let y = (f32 (tile / grid) + 0.5 - f32 grid * 0.5) * 740
    for j in first..count {
      let q = ref quads[j]
      q.x = (q.x + x) / f32 grid
      q.y = (q.y + y) / f32 grid
      q.w = q.w / f32 grid
      q.h = q.h / f32 grid
    }
  }
}

fn draw g ref std.wgpu.Gpu, r Renderer, target std.wgpu.TextureView, w u32, h u32, phase f32 = {
  use std.wgpu std.wgpu.render_pass
  let bytes = encode quads
  wgpu.queue.writebuffer g r.queue r.mesh 0 bytes[0..count * 24]
  wgpu.queue.writebuffer g r.queue r.screen 0 (encode Screen { f32 w, f32 h, phase, 0 })
  let enc = wgpu.device.createcommandencoder g r.device
  var colors = arr 1 wgpu.RenderPassColorAttachment
  colors[0] = wgpu.RenderPassColorAttachment { target, wgpu.Color { 0.045, 0.082, 0.10, 1 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.renderpass g enc colors None
  render_pass.setpipeline g pass r.pipeline
  render_pass.setbindgroup g pass 0 r.group
  render_pass.setvertexbuffer g pass 0 r.mesh 0 (u64 count * 24)
  render_pass.draw g pass 6 (u32 count) 0 0
  render_pass.end g pass
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g r.queue cmd
  wgpu.command_buffer.release g cmd
  render_pass.release g pass
  wgpu.command_encoder.release g enc
}

fn live g ref std.wgpu.Gpu, r Renderer, s std.wgpu.Surface, input rchan sys.InputRecord = {
  var w = u32 0
  var h = u32 0
  let start = monotime ()
  let cycle = 6sec
  var drawn = 0
  var grid = 1
  print "text_wave: Space toggles 1 or 16 specimens, Escape exits\n"
  loop {
    use std.wgpu
    if w != g.window.width || h != g.window.height then {
      w = g.window.width
      h = g.window.height
      wgpu.surface.configure g s { device = r.device, mode = wgpu.SdrSrgb, width = w, height = h, usage = wgpu.TEXTURE_RENDER_ATTACHMENT }
    }
    wgpu.asktick g
    select {
      recv g.rx note => wgpu.heard g (try note)
      recv g.events message => {
        let e = try message
        print "text_wave: FAILED: "
        wgpu.say e
        exit 1
      }
      recv input event => {
        let e = try event
        if e.kind == sys.Key && e.value == 1 then {
          if e.logical == 32 then {
            grid = if grid == 1 then 4 else 1
            if grid == 1 then print "text_wave: single specimen\n" else print "text_wave: 16 specimens\n"
          }
          if e.logical == std.scene.KEY_NAMED + 1 then {
            print "text_wave: presented " drawn " frames\n"
            return
          }
        }
      }
    }
    if let t = wgpu.ticked g then {
      if t.drawable && w == g.window.width && h == g.window.height then {
        let phase = f32 ((monotime () - start) % cycle) / f32 cycle
        layout phase grid
        let tex = wgpu.surface.getcurrenttexture g s
        let view = wgpu.texture.createview g tex
        draw g r view w h phase
        wgpu.surface.present g s
        wgpu.texture_view.release g view
        wgpu.texture.release g tex
        drawn = drawn + 1
      }
    }
  }
}

-- One whole cycle of fixed phases, fenced frame by frame. The companion
-- display readbacks run separately so PNG encoding and vblank are untimed.
const FRAMES int = 120

fn measure g ref std.wgpu.Gpu, r Renderer, view std.wgpu.TextureView, w u32, h u32, grid int = {
  for i in 0..8 {
    let phase = f32 i / 8
    layout phase grid
    draw g r view w h phase
  }
  assert std.wgpu.queue.onsubmittedworkdone g r.queue
  var cpu = 0
  var total = 0
  var slowest = 0
  for i in 0..FRAMES {
    let start = cpuTicks ()
    let phase = f32 i / f32 FRAMES
    layout phase grid
    cpu = cpu + (cpuTicks () - start)
    draw g r view w h phase
    assert std.wgpu.queue.onsubmittedworkdone g r.queue
    let elapsed = cpuTicks () - start
    total = total + elapsed
    if elapsed > slowest then slowest = elapsed
  }
  print "text_wave: " w "x" h ", " FRAMES " frames, " count " glyph quads/frame; shape+place mean " (cpu * 1000000 / cpuHz () / FRAMES) " us, frame through queue completion mean " (total * 1000000 / cpuHz () / FRAMES) " us, max " (slowest * 1000000 / cpuHz ()) " us\n"
}

fn bench g ref std.wgpu.Gpu, r Renderer, owner ref Owner = {
  use std.wgpu std.text std.scene.host std.display
  let m = try display.info host.Mode owner.display
  assert m.pitch == m.w * 4 && m.pitch % 256 == 0
  let extent = wgpu.Extent3D { m.w, m.h, 1 }
  let tex = wgpu.device.createtexture g r.device wgpu.TextureDescriptor { extent, wgpu.FORMAT_BGRA8UNORM, wgpu.TEXTURE_COPY_SRC + wgpu.TEXTURE_RENDER_ATTACHMENT }
  let view = wgpu.texture.createview g tex
  measure g r view m.w m.h 1
  measure g r view m.w m.h 4
  let buf = wgpu.device.createbuffer g r.device wgpu.BufferDescriptor { u64 m.pitch * u64 m.h, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  let shown = display.frames host.Shown
  let lead = try text.truetype.glyph text.inter.FONT text.face (u32 WORD[0])
  let next = try text.truetype.glyph text.inter.FONT text.face (u32 WORD[1])
  var first = arr 32 byte
  for i in 0..74 {
    let phase = if i < 72 then f32 i / 72 else 0
    layout phase (if i == 73 then 4 else 1)
    if i == 18 || i == 54 then {
      let extreme = if i == 18 then STEPS - 1 else 0
      assert quads[0].first == f32 outlines[extreme][lead].first
      assert quads[1].first != f32 outlines[extreme][next].first
    }
    draw g r view m.w m.h phase
    let slot = i % 2
    let bytes = try display.map owner.display slot
    let enc = wgpu.device.createcommandencoder g r.device
    wgpu.command_encoder.copytexturetobuffer g enc { texture = tex } wgpu.TexelCopyBufferInfo { buf, 0, m.pitch, m.h } extent
    let cmd = wgpu.command_encoder.finish g enc
    wgpu.queue.submit g r.queue cmd
    let size = int m.pitch * int m.h
    assert wgpu.buffer.mapasync g buf wgpu.MAP_READ 0 (u64 size) bytes
    wgpu.buffer.unmap g buf
    wgpu.command_buffer.release g cmd
    wgpu.command_encoder.release g enc
    if i == 0 || i == 18 || i >= 72 then {
      let hash = sha256 bytes[0..size]
      if i == 0 then { first = hash }
      if i == 0 || i == 73 then {
        var ink = 0
        for pixel in 0..size / 4 { if bytes[pixel * 4 + 2] > 180 then ink = ink + 1 }
        assert ink > int m.w * int m.h / 100
      }
      if i != 0 then {
        var same = true
        for j in 0..32 { if first[j] != hash[j] then same = false }
        assert same == (i == 72)
      }
    }
    try display.present owner.display slot
    try recv shown
  }
  print "text_wave: both densities drew ink, weight crests and troughs passed and loop endpoints matched\n"
}

const SHADER str = "@group(0) @binding(0) var<uniform> screen: vec4f;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Out {\n    @builtin(position) p: vec4f,\n    @location(0) uv: vec2f,\n    @location(1) @interpolate(flat) glyph: u32,\n    @location(2) @interpolate(flat) ink: u32,\n};\n@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) origin: vec2f,\n              @location(1) extent: vec2f, @location(2) glyph: vec2f) -> Out {\n    let uv = vec2f(select(0.,1.,i==1u || i==4u || i==5u), select(0.,1.,i==2u || i==3u || i==5u));\n    let t = screen.z * 6.2831853;\n    let angle = .19 * sin(t);\n    let zoom = 1.13 - .31 * cos(t);\n    let world = origin + uv * extent;\n    let p = mat2x2f(cos(angle),sin(angle),-sin(angle),cos(angle)) * world;\n    let fit = min(screen.x / 900., screen.y / 590.);\n    var o: Out;\n    o.p = vec4f(p * fit * zoom / screen.xy * vec2f(2.,-2.), 0., 1.);\n    o.uv = uv;\n    o.glyph = u32(glyph.x);\n    o.ink = u32(glyph.y);\n    return o;\n}\n@fragment fn fs(f: Out) -> @location(0) vec4f {\n    var color = vec3f(1., .77, .35);\n    if f.ink == 1u { color = vec3f(.61, .80, .78); }\n    if f.ink == 2u { color = vec3f(.25, .45, .49); }\n    if f.ink == 3u { color = vec3f(.54, .66, .67); }\n    return vec4f(color, 1.) * coverage(f.glyph, f.uv, dpdx(f.uv), dpdy(f.uv));\n}\n"
