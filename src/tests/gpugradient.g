-- tests.gpugradient: a moving gradient on the window's WebGPU surface,
-- drawn through the wgpu library (docs/m7.md 6, acceptance 7): a client
-- of the gpu cell that asks for the surface, makes a render pipeline from
-- WGSL and then draws a frame at every tick of the screen that says a
-- drawable is there, half a second of them that it does not count
-- and then FRAMES, ten seconds at 120 Hz. Without display= there is no
-- surface, and it says so.
--
-- A tick that says no drawable is counted, nothing is drawn at it, and
-- the next is asked for: a frame drawn then is one Dawn refuses. The
-- first frame waits for such a tick as every other does. The ticks'
-- counts say how many went by without a frame; the last lines have both.
--
-- The surface is configured at the size this cell is told, which is in
-- the screen's pixels: a pixel of the gradient is a pixel of the glass,
-- and the cell says how many of them the screen has to a point. When the
-- window was resized, g.window says the new size: this cell says it
-- before its next frame, configures the surface anew at it and asks for
-- a tick again. The shader draws by the pixel, so a larger surface shows
-- more of the gradient and not a larger one, and a screen of two pixels
-- to a point shows its bands at half the size in points.
--
-- When the display sleeps, as when the window is minimized or wholly
-- covered, this cell says so, draws nothing and asks for no tick until
-- the display is awake, and then goes on with the frame it was at. An
-- error of the device's is printed, and fails the run.
-- ./run.sh display=1 gpu=0 _build/apps/gpu.bin _build/tests/gpugradient.g.bin

-- Ten seconds at 120 Hz.
const FRAMES int = 1200

-- Half a second, in ns, of frames drawn first and not counted, 60 at
-- 120 Hz: a run's first eight frames lose 2 to 5 ticks as the window
-- server brings the layer to the glass, which acceptance 7 leaves out
-- (docs/m7.md 8; docs/measurements/m7-fullscreen-chrome.md).
const STARTNS int = 500000000

-- One triangle that covers the target, colored by where a pixel is and
-- by the frame's number, the one thing that changes from frame to frame.
const GRADIENT str = "\n@group(0) @binding(0) var<uniform> frame: vec4<u32>;\n@vertex\nfn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {\n    return vec4<f32>(f32(i32(i & 1u) * 4 - 1), f32(i32(i >> 1u) * 4 - 1), 0.0, 1.0);\n}\n@fragment\nfn fs(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {\n    let t = f32(frame.x);\n    let r = abs(fract((p.x + 4.0 * t) / 640.0) * 2.0 - 1.0);\n    let g = abs(fract((p.y + 2.0 * t) / 400.0) * 2.0 - 1.0);\n    let b = abs(fract(t / 240.0) * 2.0 - 1.0);\n    return vec4<f32>(r, g, b, 1.0);\n}\n"

-- The shader's uniform, the frame's number first.
type Number = rec
  x u32,
  y u32,
  z u32,
  w u32

-- What a frame is drawn with, made once.
type Scene = rec
  surface std.wgpu.Surface,
  mode std.wgpu.PresentationMode,
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  pipeline std.wgpu.RenderPipeline,
  group std.wgpu.BindGroup,
  uniform std.wgpu.Buffer

-- The window as the surface was last configured for it, and what the run
-- counts: the configures after the first, the display's sleeps, the
-- ticks that said no drawable and the device's errors, the first three
-- of the counted frames alone.
global surface std.wgpu.Window

global resizes int
global sleeps int
global without int
global errors int

fn main = std.wgpu.runsurface { g s =>
  if let it = s then gradient g it else fail "no surface: run with display=1, and with no other cell that has it"
}

-- The first frame's tick, and then a frame and the tick after it, at
-- which the next is drawn: the last frame's tick is waited for too.
fn gradient g ref std.wgpu.Gpu, it std.wgpu.Surface = {
  let freq = hz ()
  surface = g.window
  print "gpugradient: the surface is "
  size ()
  print ", a tick every " surface.periodns " ns, EDR headroom " surface.headroom "\n"
  let mode = if std.wgpu.surface.supports surface std.wgpu.EdrLinearP3 then std.wgpu.EdrLinearP3 else std.wgpu.SdrSrgb
  let adapter = try std.wgpu.requestadapter g
  let dev = try std.wgpu.adapter.requestdevice g adapter
  let module = std.wgpu.device.createshadermodule g dev GRADIENT
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  var attributes = arr 1 std.wgpu.VertexAttribute
  var targets = arr 1 std.wgpu.ColorTargetState
  targets[0] = std.wgpu.ColorTargetState { format = std.wgpu.surface.format mode, writemask = std.wgpu.COLOR_WRITE_ALL }
  let desc = std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module }
  let pipeline = std.wgpu.device.createrenderpipeline g dev desc "vs" buffers[0..0] attributes[0..0] "fs" targets[0..1]
  let uniform = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 16, std.wgpu.BUFFER_UNIFORM + std.wgpu.BUFFER_COPY_DST }
  let layout = std.wgpu.renderpipeline.getbindgrouplayout g pipeline 0
  var entries = arr 1 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = uniform, size = 16 }
  let group = std.wgpu.device.createbindgroup g dev layout entries[0..1]
  let queue = std.wgpu.device.getqueue g dev
  let scene = Scene { it, mode, dev, queue, pipeline, group, uniform }
  if takesize g then said ()
  configure g scene
  print "gpugradient: an adapter, a device, a shader from WGSL, a pipeline, the surface configured\n"
  ticktodraw g scene
  let start = if surface.periodns == 0 then 0 else STARTNS / int surface.periodns
  for k in 0..start {
    draw g scene k
    ticktodraw g scene
  }
  var first = 0
  var last = 0
  var gaps = 0
  var longest = 0
  var where = arr 8 int
  let t0 = ticks ()
  for k in 0..FRAMES {
    draw g scene (start + k)
    let tick = ticktodraw g scene
    if k == 0 then {
      first = tick
      resizes = 0
      sleeps = 0
      without = 0
    }
    if k != 0 && tick - last > 1 then {
      if gaps < 8 then where[gaps] = k
      gaps = gaps + 1
      if tick - last - 1 > longest then longest = tick - last - 1
    }
    last = tick
  }
  let ms = (ticks () - t0) * 1000 / freq
  print "gpugradient: " start " frames first, not counted; then " FRAMES " frames in " ms " ms, " (if ms == 0 then 0 else FRAMES * 1000 / ms) " a second; the screen ticked " (last - first + 1) " times meanwhile, " (last - first + 1 - FRAMES) " of them without a frame; the surface configured anew " resizes " times; the display slept " sleeps " times\n"
  print "gpugradient: " gaps " gaps, the longest of " longest " ticks; the first before counted frames"
  for i in 0..gaps { if i < 8 then print " " where[i] }
  print "; " without " ticks said no drawable, and nothing was drawn at them\n"
  if errors != 0 then {
    print "gpugradient: FAILED: the device reported " errors " errors\n"
    exit 1
  }
  print "gpugradient: ok\n"
}

-- One frame: the frame's number into the uniform, and the triangle drawn
-- on the surface's texture and presented. What it made is released.
fn draw g ref std.wgpu.Gpu, scene Scene, k int = {
  std.wgpu.queue.writebuffer g scene.queue scene.uniform 0 (encode Number { u32 k, 0, 0, 0 })
  let texture = std.wgpu.surface.getcurrenttexture g scene.surface
  let view = std.wgpu.texture.createview g texture
  let encoder = std.wgpu.device.createcommandencoder g scene.device
  var attachments = arr 1 std.wgpu.RenderPassColorAttachment
  attachments[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  std.wgpu.renderpass.setpipeline g pass scene.pipeline
  std.wgpu.renderpass.setbindgroup g pass 0 scene.group
  std.wgpu.renderpass.draw g pass 3 1 0 0
  std.wgpu.renderpass.end g pass
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g scene.queue commands
  std.wgpu.commandbuffer.release g commands
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g encoder
  std.wgpu.textureview.release g view
  std.wgpu.surface.present g scene.surface
  std.wgpu.texture.release g texture
}

-- The surface configured at the size this cell was last told.
fn configure g ref std.wgpu.Gpu, scene Scene = std.wgpu.surface.configure g scene.surface std.wgpu.SurfaceConfiguration { scene.device, scene.mode, std.wgpu.TEXTURE_RENDER_ATTACHMENT, surface.width, surface.height, std.wgpu.ALPHA_OPAQUE, std.wgpu.PRESENT_FIFO }

-- The tick to draw a frame at: the first that says a drawable is there,
-- its count. A tick that says none is counted and the next asked for.
-- When the window was resized, the surface is configured anew at the
-- first tick, and the tick to draw at is one asked for after that: the
-- drawable it says is of the new size. Once: a size told meanwhile is the
-- next frame's.
fn ticktodraw g ref std.wgpu.Gpu, scene Scene -> int = {
  var configured = false
  loop {
    let t = nexttick g
    if !configured && takesize g then {
      configure g scene
      said ()
      resizes = resizes + 1
      configured = true
    } else if t.drawable then return int t.count else without = without + 1
  }
  0
}

-- The screen's next tick, asked for and waited for. When the display
-- goes to sleep the tick does not come: the sleep is said and waited
-- out, and the tick asked for again. What the device said meanwhile is
-- printed.
fn nexttick g ref std.wgpu.Gpu -> std.wgpu.Tick = {
  loop {
    let t = std.wgpu.tick g
    heard g
    if let tick = t then return tick
    print "gpugradient: the display sleeps\n"
    sleeps = sleeps + 1
    std.wgpu.wake g
    heard g
    print "gpugradient: the display is awake\n"
  }
  std.wgpu.Tick { }
}

-- The device's errors, each printed and counted, and its loss, which
-- ends the run.
fn heard g ref std.wgpu.Gpu = {
  var more = true
  while more {
    select {
      recv g.events e => match e {
        std.wgpu.Error d k m => {
          print "gpugradient: the device said: "
          std.wgpu.say e
          errors = errors + 1
        }
        std.wgpu.Lost d r m => {
          print "gpugradient: FAILED: "
          std.wgpu.say e
          exit 1
        }
      }
      default => { more = false }
    }
  }
}

-- The size this cell was told becomes the surface's: true when it was
-- another.
fn takesize g ref std.wgpu.Gpu -> bool = {
  let other = g.window.width != surface.width || g.window.height != surface.height
  if g.window.headroom != surface.headroom then print "gpugradient: EDR headroom " g.window.headroom "\n"
  surface = g.window
  other
}

fn said = {
  print "gpugradient: the surface is now "
  size ()
  print "\n"
}

-- The surface's size, and how many of its pixels the screen has to a
-- point.
fn size = print surface.width "x" surface.height " pixels, " surface.scale " to a point"

fn fail what str = {
  print "gpugradient: FAILED: " what "\n"
  exit 1
}
