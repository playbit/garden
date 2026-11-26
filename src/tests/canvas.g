-- The same two submissions to an offscreen texture and a window drawable.
-- ./run.sh display=800x600 incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/canvas.g.bin
global batch std.canvas.Batch

fn main = std.wgpu.runsurface { g surface =>
  let adapter = try std.wgpu.requestadapter g
  let device = try std.wgpu.adapter.requestdevice g adapter
  let queue = std.wgpu.device.getqueue g device
  var renderer = std.canvas.start g device queue std.wgpu.FORMAT_RGBA16FLOAT
  var pixel = arr 8 byte
  store pixel 0 (u64 0x3C00000000004000)
  let red = std.canvas.picture g renderer 1 1 std.wgpu.FORMAT_RGBA16FLOAT pixel
  store pixel 0 (u64 0x3C003C0000000000)
  let blue = std.canvas.picture g renderer 1 1 std.wgpu.FORMAT_RGBA16FLOAT pixel
  let target = std.wgpu.device.createtexture g device std.wgpu.TextureDescriptor { std.wgpu.Extent3D { 8, 1, 1 }, std.wgpu.FORMAT_RGBA16FLOAT, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  draw g renderer target 8 1 red.group blue.group
  if let s = surface then {
    std.wgpu.surface.configure g s std.wgpu.SurfaceConfiguration { device = device, mode = std.wgpu.EdrLinearP3, width = g.window.width, height = g.window.height, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
    loop { if let tick = std.wgpu.tick g then { if tick.drawable then break } else std.wgpu.wake g }
    let drawable = std.wgpu.surface.getcurrenttexture g s
    draw g renderer drawable g.window.width g.window.height red.group blue.group
    std.wgpu.surface.present g s
  }
  print "canvas: samples across two submissions passed\n"
}

fn draw g ref std.wgpu.Gpu, renderer ref std.canvas.Renderer, target std.wgpu.Texture, w u32, h u32, red std.wgpu.BindGroup, blue std.wgpu.BindGroup = {
  let view = std.wgpu.texture.createview g target
  std.canvas.begin g renderer batch std.canvas.Screen { w, h, 2, 0 }
  let clip = std.canvas.clipto (std.canvas.clipto std.canvas.Clip { 0, 0, int w, int h } 1 0 6 1) 2 0 4 1
  let texel = std.canvas.Clip { 0, 0, 1, 1 }
  for i in 0..std.canvas.INSTANCES - 2 { std.canvas.rect batch clip 2 0 1 1 0x3C003C0000000000 0 }
  std.canvas.image batch clip 1 0 3 1 texel red 0
  std.canvas.image batch clip 4 0 1 1 texel blue 0
  std.canvas.part g renderer batch red view
  std.canvas.rect batch clip 3 0 1 1 0x380000003C000000 0
  std.canvas.image batch clip 5 0 3 1 texel red 0
  std.canvas.part g renderer batch red view
  let buf = std.wgpu.device.createbuffer g renderer.device std.wgpu.BufferDescriptor { 64, std.wgpu.BUFFER_COPY_DST + std.wgpu.BUFFER_MAP_READ }
  let enc = std.wgpu.device.createcommandencoder g renderer.device
  std.wgpu.commandencoder.copytexturetobuffer g enc std.wgpu.TexelCopyTextureInfo { texture = target } std.wgpu.TexelCopyBufferInfo { buf, 0, 256, 1 } std.wgpu.Extent3D { 8, 1, 1 }
  let cmd = std.wgpu.commandencoder.finish g enc
  std.wgpu.queue.submit g renderer.queue cmd
  var px = arr 64 byte
  assert std.wgpu.buffer.mapasync g buf std.wgpu.MAP_READ 0 64 px
  assert load u64 px 8 == 0 && load u64 px 16 == 0x3C00000000004000
  assert load u64 px 24 == 0x3C00000038003C00 && load u64 px 32 == 0x3C003C0000000000
  assert load u64 px 40 == 0x3C00000000004000 && load u64 px 48 == 0
  std.wgpu.buffer.unmap g buf
  std.wgpu.buffer.release g buf
  std.wgpu.commandbuffer.release g cmd
  std.wgpu.commandencoder.release g enc
  std.wgpu.textureview.release g view
}
