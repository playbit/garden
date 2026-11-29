-- A fixed offscreen specimen. The normal monochrome pipeline remains the control.
type Owner = rec display cap Display

fn main = {
  let out, boot = endpoint std.scene.host.Boot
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

fn scalar bytes str, offset int -> f32 = load f32 bytes (4 * offset)

-- Each record is a disjoint piece of one paint's outline. The fragment adds
-- their coverages before applying color. All pieces use the normal Slug atlas.
-- The three glyphs occupy 591 KiB after preparation.
fn atlas g ref std.wgpu.Gpu, dev std.wgpu.Device, q std.wgpu.Queue, paints view byte -> std.wgpu.TextureView = {
  use std.wgpu
  let cm = try memcreate ((fixture.CURVES + 4095) / 4096 * 4096)
  let curves = try map cm
  fixture.curves curves
  let am = try memcreate (640 * 1024)
  let words = try map am
  var end = 0
  var i = 0
  var paths = 0
  while i < fixture.CURVES / 4 {
    use std.outline
    let dst = 4 * int (load u32 curves (4 * i))
    let n = int (load u32 curves (4 * i + 4))
    i = i + 2
    var path = outline.Path { }
    for j in 0..n {
      let a = outline.Point { scalar curves i, scalar curves (i + 1) }
      let b = outline.Point { scalar curves (i + 2), scalar curves (i + 3) }
      let c = outline.Point { scalar curves (i + 4), scalar curves (i + 5) }
      push path.curves outline.Curve { a, b, c }
      i = i + 6
    }
    var p = try outline.prepare path words end
    store paints dst (u32 p.first)
    store paints (dst + 4) p.bounds.x
    store paints (dst + 8) p.bounds.y
    store paints (dst + 12) p.bounds.w
    store paints (dst + 16) p.bounds.h
    end = p.end
    paths = paths + 1
  }
  let rows = (end + 255) / 256
  let extent = wgpu.Extent3D { 256, u32 rows, 1 }
  let tex = wgpu.device.createtexture g dev wgpu.TextureDescriptor { extent, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_COPY_DST + wgpu.TEXTURE_TEXTURE_BINDING }
  wgpu.queue.writetexture g q wgpu.TexelCopyTextureInfo { texture = tex } words[0..rows * 1024] wgpu.TexelCopyBufferLayout { 0, 1024 } extent
  print "colrv1: " paths " outline pieces, " (rows * 1024) " atlas bytes, " fixture.PAINTS " paint bytes\n"
  wgpu.texture.createview g tex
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
  let module = std.outline.gpu.module g dev fixture.SHADER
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
  let layout = wgpu.computepipeline.getbindgrouplayout g pipe 0
  let group = device.createbindgroup g dev layout entries
  let enc = device.createcommandencoder g dev
  let pass = wgpu.commandencoder.begincomputepass g enc
  wgpu.computepass.setpipeline g pass pipe
  wgpu.computepass.setbindgroup g pass 0 group
  wgpu.computepass.dispatchworkgroups g pass 60 23 1
  wgpu.computepass.end g pass
  wgpu.commandencoder.copybuffertobuffer g enc pixels 0 read 0 (u64 SIZE)
  let cmd = wgpu.commandencoder.finish g enc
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
  let mode = try displayinfo host.Mode owner.display
  assert int mode.w >= WIDTH && int mode.h >= 3 * HEIGHT
  let shown = frames host.Shown
  for slot in 0..2 {
    let dst = try displaymap owner.display slot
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
    let frame = try displaypresent owner.display slot
    let event = try recv shown
  }
  print "colrv1: presented 24 and 128 px/em on black, white and alpha\n"
}
