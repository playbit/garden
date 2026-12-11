-- Render a complete page by base glyph ID. Both sizes reuse the uploaded vectors.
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

type Sheet = rec
  first u32,
  count u32,
  em u32,
  cols u32

type Renderer = rec
  dev std.wgpu.Device,
  q std.wgpu.Queue,
  pipe std.wgpu.ComputePipeline,
  table std.wgpu.BindGroup,
  uniform std.wgpu.Buffer,
  pixels std.wgpu.Buffer,
  read std.wgpu.Buffer

-- Six enlarged glyphs are the largest sheet, with black, white and alpha words.
const MAX_BYTES int = 6 * 200 * 192 * 12

fn run g ref std.wgpu.Gpu, owner ref Owner = {
  use std.wgpu std.wgpu.device std.text.colr std.scene.host
  let adapter = try wgpu.requestadapter g
  assert adapter.backend != wgpu.BACKEND_NULL
  let dev = try wgpu.adapter.requestdevice g adapter
  let q = device.getqueue g dev
  let pm = try memcreate ((fixture.PAGE + 4095) / 4096 * 4096)
  let storage = try map pm
  let packed = storage[0..fixture.PAGE]
  fixture.page packed
  let page = try colr.open packed
  var expected = arr fixture.GIDS byte
  fixture.gids expected
  assert expected.len == page.count * 4
  for i in 0..page.count {
    let gid = load u32 expected (4 * i)
    let index = if let slot = colr.slot packed page gid then slot else -1
    if index != i then {
      print "noto: glyph " gid " expected at slot " i ", lookup returned " index "\n"
      panic "packed glyph lookup failed"
    }
  }
  let paints = packed[page.paints..page.curves]
  let curves = packed[page.curves..fixture.PAGE]
  let am = try memcreate (1024 * 1024)
  let words = try map am
  let atlas = colr.atlas g dev q curves paints words
  let program = device.createbuffer g dev wgpu.BufferDescriptor { u64 paints.len, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST }
  wgpu.queue.writebuffer g q program 0 paints
  let module = colr.module g dev fixture.SHADER
  var r = Renderer { dev = dev, q = q, pipe = device.createcomputepipeline g dev module "main" }
  r.uniform = device.createbuffer g dev wgpu.BufferDescriptor { 16, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST }
  r.pixels = device.createbuffer g dev wgpu.BufferDescriptor { u64 MAX_BYTES, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC }
  r.read = device.createbuffer g dev wgpu.BufferDescriptor { u64 MAX_BYTES, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  var entries = arr 4 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = wgpu.texture.createview g atlas.texture }
  entries[1] = wgpu.BindGroupEntry { binding = 1, buffer = program, size = u64 paints.len }
  entries[2] = wgpu.BindGroupEntry { binding = 2, buffer = r.pixels, size = u64 MAX_BYTES }
  entries[3] = wgpu.BindGroupEntry { binding = 3, buffer = r.uniform, size = 16 }
  let layout = wgpu.compute_pipeline.getbindgrouplayout g r.pipe 0
  r.table = device.createbindgroup g dev layout entries
  let rm = try memcreate ((MAX_BYTES + 4095) / 4096 * 4096)
  let readback = try map rm
  let mode = try std.display.info host.Mode owner.display
  let first = try std.display.map owner.display 0
  let second = try std.display.map owner.display 1
  let shown = std.display.frames host.Shown
  var frame = 0
  for i in 0..1 + (page.count + 5) / 6 {
    let start = if i == 0 then 0 else (i - 1) * 6
    let n = if i == 0 then page.count else if page.count - start < 6 then page.count - start else 6
    let em = if i == 0 then 32 else 128
    let cols = if i == 0 then 16 else 6
    let w = cols * em * 25 / 16
    let h = (n + cols - 1) / cols * em * 3 / 2
    assert w <= int mode.w && h * 3 <= int mode.h
    let bytes = readback[0..w * h * 12]
    draw g r Sheet { u32 start, u32 n, u32 em, u32 cols } w h bytes
    let slot = i % 2
    if slot == 0 then present first bytes mode w h else present second bytes mode w h
    frame = try std.display.present owner.display slot
    try recv shown
  }
  print "noto: " page.count " base glyphs at 32 and 128 px/em, " atlas.pieces " pieces, " atlas.bytes " atlas bytes, " paints.len " paint bytes, last frame " frame "\n"
}

fn draw g ref std.wgpu.Gpu, r Renderer, sheet Sheet, w int, h int, dst view byte = {
  use std.wgpu std.wgpu.compute_pass
  wgpu.queue.writebuffer g r.q r.uniform 0 (encode sheet)
  let enc = wgpu.device.createcommandencoder g r.dev
  let pass = wgpu.command_encoder.begincomputepass g enc
  compute_pass.setpipeline g pass r.pipe
  compute_pass.setbindgroup g pass 0 r.table
  compute_pass.dispatchworkgroups g pass (u32 ((w + 7) / 8)) (u32 ((h + 7) / 8)) 1
  compute_pass.end g pass
  wgpu.command_encoder.copybuffertobuffer g enc r.pixels 0 r.read 0 (u64 dst.len)
  let cmd = wgpu.command_encoder.finish g enc
  wgpu.queue.submit g r.q cmd
  assert wgpu.buffer.mapasync g r.read wgpu.MAP_READ 0 (u64 dst.len) dst
  wgpu.buffer.unmap g r.read
  wgpu.command_buffer.release g cmd
  compute_pass.release g pass
  wgpu.command_encoder.release g enc
}

fn present dst view byte, pixels str, mode std.scene.host.Mode, w int, h int = {
  for row in 0..3 {
    for y in 0..h {
      let dest = ((int mode.h - 3 * h) / 2 + row * h + y) * int mode.pitch + 4 * ((int mode.w - w) / 2)
      for x in 0..w { store dst (dest + x * 4) (load u32 pixels (((y * w + x) * 3 + row) * 4)) }
    }
  }
}
