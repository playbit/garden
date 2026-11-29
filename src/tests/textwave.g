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
  let out, boot = endpoint std.scene.host.Boot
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
        let r = start g
        if let s = surface then live g r s (clone input) else bench g r owner
      } else panic "missing GPU receive endpoint"
    } else panic "missing GPU send endpoint"
  } else panic "missing Display"
}

fn start g ref std.wgpu.Gpu -> Renderer = {
  let adapter = try std.wgpu.requestadapter g
  assert adapter.backend != std.wgpu.BACKEND_NULL
  let dev = try std.wgpu.adapter.requestdevice g adapter
  let q = std.wgpu.device.getqueue g dev
  let module = std.outline.gpu.module g dev SHADER
  var layouts = arr 1 std.wgpu.VertexBufferLayout
  layouts[0] = std.wgpu.VertexBufferLayout { 24, std.wgpu.STEP_INSTANCE, 3 }
  var attrs = arr 3 std.wgpu.VertexAttribute
  for i in 0..3 {
    attrs[i] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_FLOAT32X2, u64 (i * 8), u32 i }
  }
  let over = std.wgpu.BlendComponent { std.wgpu.BLENDOP_ADD, std.wgpu.BLEND_ONE, std.wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var colors = arr 1 std.wgpu.ColorTargetState
  colors[0] = std.wgpu.ColorTargetState { format = std.wgpu.FORMAT_BGRA8UNORM, writemask = std.wgpu.COLOR_WRITE_ALL, blend = std.wgpu.BlendState { over, over } }
  let pipe = std.wgpu.device.createrenderpipeline g dev std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module, topology = std.wgpu.TOPOLOGY_TRIANGLE_LIST } "vs" layouts attrs "fs" colors
  let screen = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 16, std.wgpu.BUFFER_UNIFORM + std.wgpu.BUFFER_COPY_DST }
  let mesh = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { u64 CAPACITY * 24, std.wgpu.BUFFER_VERTEX + std.wgpu.BUFFER_COPY_DST }
  var entries = arr 2 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = screen, size = 16 }
  entries[1] = std.wgpu.BindGroupEntry { binding = 1, textureview = atlas g dev q }
  let layout = std.wgpu.renderpipeline.getbindgrouplayout g pipe 0
  Renderer { dev, q, pipe, screen, mesh, std.wgpu.device.createbindgroup g dev layout entries }
}

fn atlas g ref std.wgpu.Gpu, dev std.wgpu.Device, q std.wgpu.Queue -> std.wgpu.TextureView = {
  assert std.wgpu.queue.onsubmittedworkdone g q
  let t = ticks ()
  let mem = try memcreate 2097152
  let words = try map mem
  var end = 0
  std.text.fontinit ()
  for i in 0..STEPS {
    coords[i] = std.text.variation.coord (100 + (800 * i + (STEPS - 1) / 2) / (STEPS - 1))
    for j in 0..WORD.len { cache WORD[j..j + 1] i words (ref end) }
    cache DETAIL i words (ref end)
  }
  let rows = (end + std.outline.WIDTH - 1) / std.outline.WIDTH
  let extent = std.wgpu.Extent3D { u32 std.outline.WIDTH, u32 rows, 1 }
  let tex = std.wgpu.device.createtexture g dev std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_RGBA8UNORM, std.wgpu.TEXTURE_COPY_DST + std.wgpu.TEXTURE_TEXTURE_BINDING }
  let size = rows * std.outline.WIDTH * 4
  std.wgpu.queue.writetexture g q std.wgpu.TexelCopyTextureInfo { texture = tex } words[0..size] std.wgpu.TexelCopyBufferLayout { 0, extent.width * 4 } extent
  assert std.wgpu.queue.onsubmittedworkdone g q
  print "textwave: prepared " STEPS " weights and uploaded " size " atlas bytes in " ((ticks () - t) * 1000 / hz ()) " ms\n"
  std.wgpu.texture.createview g tex
}

fn cache text str, step int, words view byte, end ref int = {
  let run = std.text.shape text coords[step]
  for glyph in run.glyphs {
    if glyph.invisible != 0 || outlines[step][glyph.id].end != 0 then continue
    var path = try std.text.truetype.path std.text.fontbytes std.text.face glyph.id run.coord
    if path.curves.len == 0 then continue
    let p = try std.outline.prepare path words (copy end)
    outlines[step][glyph.id] = p
    end = p.end
  }
}

-- A smooth periodic wave in turns, with its crest at 1/4 and trough at 3/4.
fn weight turns f32 -> int = {
  let x = (turns - f32 (trunc (float turns))) * 2 - 1
  let y = -4 * x * (1 - (if x < 0 then -x else x))
  trunc (float ((1 + y) * f32 (STEPS - 1) * 0.5 + 0.5))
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
      let advance = span DETAIL step (f32 ((j - 5) * 105 - 44)) (baseline + 25) 16 3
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
  let bytes = encode quads
  std.wgpu.queue.writebuffer g r.queue r.mesh 0 bytes[0..count * 24]
  std.wgpu.queue.writebuffer g r.queue r.screen 0 (encode Screen { f32 w, f32 h, phase, 0 })
  let enc = std.wgpu.device.createcommandencoder g r.device
  var colors = arr 1 std.wgpu.RenderPassColorAttachment
  colors[0] = std.wgpu.RenderPassColorAttachment { target, std.wgpu.Color { 0.045, 0.082, 0.10, 1 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.renderpass g enc colors None
  std.wgpu.renderpass.setpipeline g pass r.pipeline
  std.wgpu.renderpass.setbindgroup g pass 0 r.group
  std.wgpu.renderpass.setvertexbuffer g pass 0 r.mesh 0 (u64 count * 24)
  std.wgpu.renderpass.draw g pass 6 (u32 count) 0 0
  std.wgpu.renderpass.end g pass
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g r.queue cmd
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g enc
}

fn live g ref std.wgpu.Gpu, r Renderer, s std.wgpu.Surface, input rchan sys.InputRecord = {
  var w = u32 0
  var h = u32 0
  let start = clock ()
  let cycle = 6000000000
  var drawn = 0
  var grid = 1
  print "textwave: Space toggles 1 or 16 specimens, Escape exits\n"
  loop {
    if w != g.window.width || h != g.window.height then {
      w = g.window.width
      h = g.window.height
      std.wgpu.surface.configure g s std.wgpu.SurfaceConfiguration { device = r.device, mode = std.wgpu.SdrSrgb, width = w, height = h, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT }
    }
    std.wgpu.asktick g
    select {
      recv g.rx note => std.wgpu.heard g note
      recv g.events e => {
        print "textwave: FAILED: "
        std.wgpu.say e
        exit 1
      }
      recv input e => if e.kind == sys.Key && e.value == 1 then {
        if e.code == 57 then {
          grid = if grid == 1 then 4 else 1
          if grid == 1 then print "textwave: single specimen\n" else print "textwave: 16 specimens\n"
        }
        if e.code == 1 then {
          print "textwave: presented " drawn " frames\n"
          return
        }
      }
    }
    if let t = std.wgpu.ticked g then {
      if t.drawable && w == g.window.width && h == g.window.height then {
        let phase = f32 ((clock () - start) % cycle) / f32 cycle
        layout phase grid
        let tex = std.wgpu.surface.getcurrenttexture g s
        let view = std.wgpu.texture.createview g tex
        draw g r view w h phase
        std.wgpu.surface.present g s
        std.wgpu.textureview.release g view
        std.wgpu.texture.release g tex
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
    let start = ticks ()
    let phase = f32 i / f32 FRAMES
    layout phase grid
    cpu = cpu + (ticks () - start)
    draw g r view w h phase
    assert std.wgpu.queue.onsubmittedworkdone g r.queue
    let elapsed = ticks () - start
    total = total + elapsed
    if elapsed > slowest then slowest = elapsed
  }
  print "textwave: " w "x" h ", " FRAMES " frames, " count " glyph quads/frame; shape+place mean " (cpu * 1000000 / hz () / FRAMES) " us, frame through queue completion mean " (total * 1000000 / hz () / FRAMES) " us, max " (slowest * 1000000 / hz ()) " us\n"
}

fn bench g ref std.wgpu.Gpu, r Renderer, owner ref Owner = {
  let m = try displayinfo std.scene.host.Mode owner.display
  assert m.pitch == m.w * 4 && m.pitch % 256 == 0
  let extent = std.wgpu.Extent3D { m.w, m.h, 1 }
  let tex = std.wgpu.device.createtexture g r.device std.wgpu.TextureDescriptor { extent, std.wgpu.FORMAT_BGRA8UNORM, std.wgpu.TEXTURE_COPY_SRC + std.wgpu.TEXTURE_RENDER_ATTACHMENT }
  let view = std.wgpu.texture.createview g tex
  measure g r view m.w m.h 1
  measure g r view m.w m.h 4
  let buf = std.wgpu.device.createbuffer g r.device std.wgpu.BufferDescriptor { u64 m.pitch * u64 m.h, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
  let shown = frames std.scene.host.Shown
  let lead = try std.text.truetype.glyph std.text.fontbytes std.text.face (u32 WORD[0])
  let next = try std.text.truetype.glyph std.text.fontbytes std.text.face (u32 WORD[1])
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
    let bytes = try displaymap owner.display slot
    let enc = std.wgpu.device.createcommandencoder g r.device
    std.wgpu.commandencoder.copytexturetobuffer g enc std.wgpu.TexelCopyTextureInfo { texture = tex } std.wgpu.TexelCopyBufferInfo { buf, 0, m.pitch, m.h } extent
    let cmd = std.wgpu.commandencoder.finish g enc
    std.wgpu.queue.submit g r.queue cmd
    let size = int m.pitch * int m.h
    assert std.wgpu.buffer.mapasync g buf std.wgpu.MAP_READ 0 (u64 size) bytes
    std.wgpu.buffer.unmap g buf
    std.wgpu.commandbuffer.release g cmd
    std.wgpu.commandencoder.release g enc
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
    let n = try displaypresent owner.display slot
    let frame = try recv shown
  }
  print "textwave: both densities drew ink, weight crests and troughs passed and loop endpoints matched\n"
}

const SHADER str = "@group(0) @binding(0) var<uniform> screen: vec4f;\n@group(0) @binding(1) var image: texture_2d<f32>;\nstruct Out {\n    @builtin(position) p: vec4f,\n    @location(0) uv: vec2f,\n    @location(1) @interpolate(flat) glyph: u32,\n    @location(2) @interpolate(flat) ink: u32,\n};\n@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) origin: vec2f,\n              @location(1) extent: vec2f, @location(2) glyph: vec2f) -> Out {\n    let uv = vec2f(select(0.,1.,i==1u || i==4u || i==5u), select(0.,1.,i==2u || i==3u || i==5u));\n    let t = screen.z * 6.2831853;\n    let angle = .19 * sin(t);\n    let zoom = 1.13 - .31 * cos(t);\n    let world = origin + uv * extent;\n    let p = mat2x2f(cos(angle),sin(angle),-sin(angle),cos(angle)) * world;\n    let fit = min(screen.x / 900., screen.y / 590.);\n    var o: Out;\n    o.p = vec4f(p * fit * zoom / screen.xy * vec2f(2.,-2.), 0., 1.);\n    o.uv = uv;\n    o.glyph = u32(glyph.x);\n    o.ink = u32(glyph.y);\n    return o;\n}\n@fragment fn fs(f: Out) -> @location(0) vec4f {\n    var color = vec3f(1., .77, .35);\n    if f.ink == 1u { color = vec3f(.61, .80, .78); }\n    if f.ink == 2u { color = vec3f(.25, .45, .49); }\n    if f.ink == 3u { color = vec3f(.54, .66, .67); }\n    return vec4f(color, 1.) * coverage(f.glyph, f.uv, dpdx(f.uv), dpdy(f.uv));\n}\n"
