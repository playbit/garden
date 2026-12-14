-- Six glyphs per frame. Paint each at both sizes through the stock font
-- path before moving on, so even the largest glyph stays resident.
type Owner = rec display cap Display

fn main = {
  let _, boot = endpoint std.scene.host.Boot
  var dm = try recv boot
  if let d = dm.display then {
    var owner = Owner { d }
    let im = try recv boot
    assert im.input
    var gpu = try recv boot
    while gpu.kind != u32 sys.BootGpuCell { gpu = try recv boot }
    if let tx = gpu.gpusend then {
      if let rx = gpu.gpurecv then std.wgpu.runon tx rx { g =>
        run g owner
      } else panic "missing GPU receive endpoint"
    } else panic "missing GPU send endpoint"
  } else panic "missing Display"
}

const WIDTH int = 1280
const HEIGHT int = 192 + 48
const SIZE int = WIDTH * HEIGHT * 3 * 4

fn run g ref std.wgpu.Gpu, owner ref Owner = {
  use std.wgpu std.wgpu.device std.paint std.paint.emoji std.scene.host std.text.noto
  let adapter = try wgpu.requestadapter g
  assert adapter.backend != wgpu.BACKEND_NULL
  let dev = try wgpu.adapter.requestdevice g adapter
  let q = device.getqueue g dev
  paint.start g dev q wgpu.FORMAT_RGBA16FLOAT
  let target = paint.sdr.target g (u32 WIDTH) (u32 HEIGHT)
  let module = device.createshadermodule g dev panels.PANELS
  let pipe = device.createcomputepipeline g dev module "main"
  let pixels = device.createbuffer g dev wgpu.BufferDescriptor { u64 SIZE, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC }
  let read = device.createbuffer g dev wgpu.BufferDescriptor { u64 SIZE, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var entries = arr 2 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = target.view }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = pixels, size = u64 SIZE }
  let layout = wgpu.compute_pipeline.getbindgrouplayout g pipe 0
  let group = device.createbindgroup g dev layout entries
  let mode = try std.display.info host.Mode owner.display
  assert int mode.pitch == WIDTH * 4 && int mode.h >= HEIGHT * 3
  let first = try std.display.map owner.display 0
  let second = try std.display.map owner.display 1
  let shown = std.display.frames host.Shown
  let name = noto.name ()
  assert std.scene.samename name (sha256 noto.FONT)
  var rounds = arr 1 paint.Round
  let count = noto.LAST - noto.FIRST + 1
  for frame in 0..(count + 5) / 6 {
    paint.begin g paint.Screen { f32 WIDTH, f32 HEIGHT, 1 } rounds[0..0]
    for col in 0..6 {
      let id = noto.FIRST + frame * 6 + col
      if id > noto.LAST then break
      glyph g target.view name id col 128 0
      glyph g target.view name id col 32 192
      assert emoji.preparations == id - noto.FIRST + 1 && emoji.uploads == emoji.preparations
    }
    let enc = device.createcommandencoder g dev
    let pass = wgpu.command_encoder.begincomputepass g enc
    wgpu.compute_pass.setpipeline g pass pipe
    wgpu.compute_pass.setbindgroup g pass 0 group
    wgpu.compute_pass.dispatchworkgroups g pass (u32 (WIDTH / 8)) (u32 (HEIGHT / 8)) 1
    wgpu.compute_pass.end g pass
    wgpu.command_encoder.copybuffertobuffer g enc pixels 0 read 0 (u64 SIZE)
    let cmd = wgpu.command_encoder.finish g enc
    wgpu.queue.submit g q cmd
    wgpu.command_buffer.release g cmd
    wgpu.compute_pass.release g pass
    wgpu.command_encoder.release g enc
    let slot = frame % 2
    let dst = if slot == 0 then first else second
    assert wgpu.buffer.mapasync g read wgpu.MAP_READ 0 (u64 SIZE) dst[0..SIZE]
    wgpu.buffer.unmap g read
    try std.display.present owner.display slot
    try recv shown
  }
  print "noto: " count " glyphs at 128 and 32 px/em, " emoji.preparations " preparations, " emoji.uploads " uploads\n"
}

-- Match the reference's design-space origin (-192, 1088) at each size.
fn glyph g ref std.wgpu.Gpu, target std.wgpu.TextureView, name arr 32 byte, id int, col int, em int, top int = {
  let x = col * em * 25 / 16 + em * 3 / 16
  let y = top + em * 17 / 16
  let clip = std.paint.Clip { 0, 0, f32 WIDTH, f32 HEIGHT, 0 }
  let placement = encode std.scene.Placement { id = u32 id, x = i32 (x * 64), y = i32 (y * 64) }
  std.paint.emoji.run g None (-1) name clip 0 0 (f32 em) 0x3C00000000000000 0 target { placement }
}
