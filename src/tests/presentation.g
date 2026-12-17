-- Switch modes on one window and read the clear color back from each
-- drawable. With no window, or a second client while the first owns it,
-- the surface, modes and headroom are absent.
-- ./run.sh display=800x600 gpu=0 _build/apps/gpu.g.bin _build/tests/presentation.g.bin
fn main startup cap Mailbox = std.wgpu.runsurface startup { g surface =>
  if let s = surface then {
    use std.wgpu
    assert g.window.headroom >= 1.0
    assert wgpu.surface.supports g.window wgpu.SdrSrgb
    assert wgpu.surface.supports g.window wgpu.EdrLinearP3
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    sample g s device wgpu.EdrLinearP3
    if wgpu.surface.supports g.window wgpu.EdrP3 then {
      assert wgpu.surface.format wgpu.EdrP3 == wgpu.FORMAT_RGBA16FLOAT
      sample g s device wgpu.EdrP3
      sample g s device wgpu.EdrLinearP3
      print "presentation: encoded P3 and a switch back to linear P3 passed\n"
    }
    refuseconfig g s device wgpu.FORMAT_BGRA8UNORM 1000000
    sample g s device wgpu.SdrSrgb
    let bgra8unormsrgb = u32 0x1C
    refuseconfig g s device bgra8unormsrgb g.window.width
    sample g s device wgpu.EdrLinearP3
    print "presentation: SDR and a switch back to EDR passed\n"
  } else {
    assert g.window.modes == 0 && g.window.headroom == 0.0
    print "presentation: no surface, modes or headroom\n"
  }
}

-- Exercise both Dawn's validation and Garden's advertised formats.
fn refuseconfig g ref std.wgpu.Gpu, surface std.wgpu.Surface, device std.wgpu.Device, format u32, width u32 = {
  use std.wgpu
  let queue = wgpu.device.getqueue g device
  wgpu.room 64
  wgpu.put wgpu.Head { 64, wgpu.CmdSurfaceConfigure, surface.id } 16
  wgpu.put wgpu.SurfaceConfigDesc { device = device.id, format = format, width = width, height = g.window.height, usage = wgpu.TEXTURE_RENDER_ATTACHMENT } 48
  assert wgpu.queue.onsubmittedworkdone g queue
  select {
    recv g.events e => match try e {
      wgpu.Error d kind message => {
        assert d.id == device.id && kind == wgpu.ERROR_VALIDATION
        print "presentation: " message "\n"
      }
      wgpu.Lost _ _ _ => panic "lost the device"
    }
    default => panic "expected a surface configuration validation error"
  }
  wgpu.queue.release g queue
  loop {
    if let tick = wgpu.tick g then {
      assert !tick.drawable
      break
    } else wgpu.wake g
  }
}

fn sample g ref std.wgpu.Gpu, surface std.wgpu.Surface, device std.wgpu.Device, mode std.wgpu.PresentationMode = {
  use std.wgpu
  let queue = wgpu.device.getqueue g device
  var usage = wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC
  if mode == wgpu.EdrP3 then usage = usage + wgpu.TEXTURE_TEXTURE_BINDING
  let alpha = if mode == wgpu.EdrP3 then wgpu.ALPHA_PREMULTIPLIED else wgpu.ALPHA_OPAQUE
  wgpu.surface.configure g surface { device = device, mode = mode, width = g.window.width, height = g.window.height, usage = usage, alphamode = alpha }
  loop { if let tick = wgpu.tick g then { if tick.drawable then break } else wgpu.wake g }
  let texture = wgpu.surface.getcurrenttexture g surface
  let view = wgpu.texture.createview g texture
  let out = wgpu.device.createbuffer g device wgpu.BufferDescriptor { 8, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  let encoder = wgpu.device.createcommandencoder g device
  var colors = arr 1 wgpu.RenderPassColorAttachment
  let coverage = if mode == wgpu.EdrP3 then 0.5 else 1.0
  colors[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 2.0, 0.5, 0.25, coverage }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g encoder colors[0..1]
  wgpu.render_pass.end g pass
  wgpu.command_encoder.copytexturetobuffer g encoder { texture = texture } wgpu.TexelCopyBufferInfo { out, 0, 256, 1 } wgpu.Extent3D { 1, 1, 1 }
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g queue commands
  wgpu.surface.present g surface
  var bytes = arr 8 byte
  assert wgpu.buffer.mapasync g out wgpu.MAP_READ 0 8 bytes[0..8]
  match mode {
    wgpu.SdrSrgb => assert load u32 bytes 0 == 0xFFFF8040
    wgpu.EdrP3 => assert load u64 bytes 0 == 0x3800340038004000
    wgpu.EdrLinearP3 => assert load u64 bytes 0 == 0x3C00340038004000
  }
  wgpu.buffer.unmap g out
  wgpu.buffer.release g out
  wgpu.command_buffer.release g commands
  wgpu.render_pass.release g pass
  wgpu.command_encoder.release g encoder
  wgpu.texture_view.release g view
  wgpu.texture.release g texture
  wgpu.queue.release g queue
}
