-- Switch modes on one window and read the same clear color back from each
-- drawable. With no window, or a second client while the first owns it,
-- the surface, modes and headroom are absent.
-- ./run.sh display=800x600 gpu=0 _build/apps/gpu.bin _build/tests/presentation.g.bin
fn main = std.wgpu.runsurface { g surface =>
  if let s = surface then {
    assert g.window.headroom >= 1.0
    assert std.wgpu.surface.supports g.window std.wgpu.SdrSrgb
    assert std.wgpu.surface.supports g.window std.wgpu.EdrLinearP3
    let adapter = try std.wgpu.requestadapter g
    let device = try std.wgpu.adapter.requestdevice g adapter
    sample g s device std.wgpu.EdrLinearP3
    refuseconfig g s device std.wgpu.FORMAT_BGRA8UNORM 1000000
    sample g s device std.wgpu.SdrSrgb
    let bgra8unormsrgb = u32 0x1C
    refuseconfig g s device bgra8unormsrgb g.window.width
    sample g s device std.wgpu.EdrLinearP3
    print "presentation: both modes and a switch back passed\n"
  } else {
    assert g.window.modes == 0 && g.window.headroom == 0.0
    print "presentation: no surface, modes or headroom\n"
  }
}

-- Exercise both Dawn's validation and Garden's advertised formats.
fn refuseconfig g ref std.wgpu.Gpu, surface std.wgpu.Surface, device std.wgpu.Device, format u32, width u32 = {
  let queue = std.wgpu.device.getqueue g device
  std.wgpu.room 64
  std.wgpu.put std.wgpu.Head { 64, std.wgpu.CmdSurfaceConfigure, surface.id } 16
  std.wgpu.put std.wgpu.SurfaceConfigDesc { device = device.id, format = format, width = width, height = g.window.height, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT } 48
  assert std.wgpu.queue.onsubmittedworkdone g queue
  select {
    recv g.events e => match e {
      std.wgpu.Error d kind message => {
        assert d.id == device.id && kind == std.wgpu.ERROR_VALIDATION
        print "presentation: " message "\n"
      }
      std.wgpu.Lost d reason message => panic "lost the device"
    }
    default => panic "expected a surface configuration validation error"
  }
  std.wgpu.queue.release g queue
  loop {
    if let tick = std.wgpu.tick g then {
      assert !tick.drawable
      break
    } else std.wgpu.wake g
  }
}

fn sample g ref std.wgpu.Gpu, surface std.wgpu.Surface, device std.wgpu.Device, mode std.wgpu.PresentationMode = {
  let queue = std.wgpu.device.getqueue g device
  std.wgpu.surface.configure g surface std.wgpu.SurfaceConfiguration { device = device, mode = mode, width = g.window.width, height = g.window.height, usage = std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  loop { if let tick = std.wgpu.tick g then { if tick.drawable then break } else std.wgpu.wake g }
  let texture = std.wgpu.surface.getcurrenttexture g surface
  let view = std.wgpu.texture.createview g texture
  let out = std.wgpu.device.createbuffer g device std.wgpu.BufferDescriptor { 8, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST }
  let encoder = std.wgpu.device.createcommandencoder g device
  var colors = arr 1 std.wgpu.RenderPassColorAttachment
  colors[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 2.0, 0.5, 0.25, 1.0 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder colors[0..1]
  std.wgpu.renderpass.end g pass
  std.wgpu.commandencoder.copytexturetobuffer g encoder std.wgpu.TexelCopyTextureInfo { texture = texture } std.wgpu.TexelCopyBufferInfo { out, 0, 256, 1 } std.wgpu.Extent3D { 1, 1, 1 }
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g queue commands
  std.wgpu.surface.present g surface
  var bytes = arr 8 byte
  assert std.wgpu.buffer.mapasync g out std.wgpu.MAP_READ 0 8 bytes[0..8]
  if mode == std.wgpu.SdrSrgb then assert load u32 bytes 0 == 0xFFFF8040 else assert load u64 bytes 0 == 0x3C00340038004000
  std.wgpu.buffer.unmap g out
  std.wgpu.buffer.release g out
  std.wgpu.commandbuffer.release g commands
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g encoder
  std.wgpu.textureview.release g view
  std.wgpu.texture.release g texture
  std.wgpu.queue.release g queue
}
