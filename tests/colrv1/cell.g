-- A fixed offscreen specimen. The normal monochrome pipeline remains the control.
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
      if let rx = gpu.gpurecv then std.wgpu.connect tx rx false { g =>
        run g owner
      } else panic "missing GPU receive endpoint"
    } else panic "missing GPU send endpoint"
  } else panic "missing Display"
}

-- Prepare the same geometry at both specimen sizes.
fn atlas g ref std.wgpu.Gpu, dev std.wgpu.Device, q std.wgpu.Queue, paints view byte -> std.wgpu.TextureView = {
  let cm = try memcreate ((fixture.CURVES + 4095) / 4096 * 4096)
  let curves = try map cm
  fixture.curves curves
  let am = try memcreate (640 * 1024)
  let words = try map am
  let a = std.text.colr.atlas g dev q curves[0..fixture.CURVES] paints words
  print "colrv1: " a.pieces " outline pieces, " a.bytes " atlas bytes, " fixture.PAINTS " paint bytes\n"
  std.wgpu.texture.createview g a.texture
}

const WIDTH int = 480
const HEIGHT int = 180
const SIZE int = WIDTH * HEIGHT * 12

fn run g ref std.wgpu.Gpu, owner ref Owner = {
  use std.wgpu std.wgpu.device std.scene.host
  let adapter = try wgpu.requestadapter g
  assert adapter.backend != wgpu.BACKEND_NULL
  let dev = try wgpu.adapter.requestdevice g adapter
  let q = device.getqueue g dev
  let module = std.text.colr.module g dev fixture.SHADER
  let pipe = device.createcomputepipeline g dev module "main"
  let pm = try memcreate ((fixture.PAINTS + 4095) / 4096 * 4096)
  let data = try map pm
  fixture.paints data
  let view = atlas g dev q data
  let paints = device.createbuffer g dev wgpu.BufferDescriptor { u64 fixture.PAINTS, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
  wgpu.queue.writebuffer g q paints 0 data[0..fixture.PAINTS]
  let pixels = device.createbuffer g dev wgpu.BufferDescriptor { u64 SIZE, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC }
  let read = device.createbuffer g dev wgpu.BufferDescriptor { u64 SIZE, wgpu.BUFFER_COPY_DST + wgpu.BUFFER_MAP_READ }
  var entries = arr 3 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = view }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = paints, size = u64 fixture.PAINTS }
  entries[2] = wgpu.BindGroupEntry { binding = 2, buffer = pixels, size = u64 SIZE }
  let layout = wgpu.compute_pipeline.getbindgrouplayout g pipe 0
  let group = device.createbindgroup g dev layout entries
  let enc = device.createcommandencoder g dev
  let pass = wgpu.command_encoder.begincomputepass g enc
  wgpu.compute_pass.setpipeline g pass pipe
  wgpu.compute_pass.setbindgroup g pass 0 group
  wgpu.compute_pass.dispatchworkgroups g pass 60 23 1
  wgpu.compute_pass.end g pass
  wgpu.command_encoder.copybuffertobuffer g enc pixels 0 read 0 (u64 SIZE)
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g q cmd
  let rm = try memcreate ((SIZE + 4095) / 4096 * 4096)
  let bytes = try map rm
  assert wgpu.buffer.mapasync g read wgpu.MAP_READ 0 (u64 SIZE) bytes[0..SIZE]
  wgpu.buffer.unmap g read
  for col in 0..3 {
    for size in 0..2 {
      let y = if size == 0 then 72 else 164
      let x = col * 160 + (if size == 0 then 80 else 15)
      assert bytes[((y * WIDTH + x) * 3 + 2) * 4] == 255
      assert bytes[(((if size == 0 then 0 else 150) * WIDTH + col * 160) * 3 + 2) * 4] == 0
    }
  }
  let mode = try std.display.info host.Mode owner.display
  assert int mode.w >= WIDTH && int mode.h >= 3 * HEIGHT
  let shown = std.display.frames host.Shown
  for slot in 0..2 {
    let dst = try std.display.map owner.display slot
    for row in 0..3 {
      for y in 0..HEIGHT {
        let base = ((int mode.h - 3 * HEIGHT) / 2 + row * HEIGHT + y) * int mode.pitch + (int mode.w - WIDTH) / 2 * 4
        for x in 0..WIDTH {
          let off = ((y * WIDTH + x) * 3 + row) * 4
          let blank = if row == 1 then u32 0xFFFFFFFF else 0xFF000000
          store dst (base + 4 * x) (if slot == 0 then blank else load u32 bytes off)
        }
      }
    }
    try std.display.present owner.display slot
    try recv shown
  }
  print "colrv1: presented 24 and 128 px/em on black, white and alpha\n"
}
