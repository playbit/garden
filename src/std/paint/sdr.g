-- std.paint.sdr: the painter's picture for a Display that is memory. A
-- cell with no window paints a frame into a target, a linear P3 texture
-- of the Display's size; a last pass converts that to the Display's
-- XRGB8888, and the bytes are read back to where the Display, or
-- whoever stands in for one, has them (show). A target's own pixels,
-- rows of binary16, are read back for the inspector's picture (capture).
--
--     let t = std.paint.sdr.target g w h      a target and its read back buffer
--     std.paint.sdr.start g t                 the pass that converts t, once a cell
--     ...paint onto t.view...
--     std.paint.sdr.show g bytes              t as XRGB8888 into bytes, w * h * 4 of them

-- Only the memory Display needs this conversion, after the whole scene is blended.
resource SHADER "std/paint/sdr.wgsl" = v1 "5a41f652ee8f1a85216a83f294a651f8b352227d00b774bb5a699ef830c946f3" 715

-- A target of the painter's and the buffer it is read back through: w by
-- h pixels, pitch the bytes of a row read back.
type Target = rec
  w u32,
  h u32,
  pitch u32,
  texture wgpu.Texture,
  view wgpu.TextureView,
  readback wgpu.Buffer

-- The bytes of a row of w binary16 pixels read back: w * 8 up to a
-- multiple of 256, which a copy of a texture to a buffer wants.
fn pitchof w u32 -> u32 = (w * 8 + 255) / 256 * 256

-- A target of w by h pixels, linear P3 in binary16, that a frame is
-- painted onto and read back from.
fn target g ref wgpu.Gpu, w u32, h u32 -> Target = {
  let pitch = pitchof w
  let texture = wgpu.device.createtexture g renderer.device wgpu.TextureDescriptor { wgpu.Extent3D { w, h, 1 }, wgpu.FORMAT_RGBA16FLOAT, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC + wgpu.TEXTURE_TEXTURE_BINDING }
  Target { w = w, h = h, pitch = pitch, texture = texture, view = wgpu.texture.createview g texture, readback = wgpu.device.createbuffer g renderer.device wgpu.BufferDescriptor { u64 pitch * u64 h, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
}

fn release g ref wgpu.Gpu, t Target = {
  wgpu.buffer.release g t.readback
  wgpu.textureview.release g t.view
  wgpu.texture.release g t.texture
}

-- What show converts into and reads back from, the pass that converts,
-- and the target it reads: start's.
global shown Target = Target { }

global convert wgpu.RenderPipeline
global source wgpu.BindGroup

-- The conversion of target t made: its pipeline and the XRGB8888 texture
-- of t's size it draws into. t is a multiple of 64 pixels wide, since a
-- row read back is a multiple of 256 bytes.
fn start g ref wgpu.Gpu, t Target = {
  assert t.w % 64 == 0
  let device = renderer.device
  let module = wgpu.device.createshadermodule g device SHADER
  var colors = arr 1 wgpu.ColorTargetState
  colors[0] = wgpu.ColorTargetState { format = wgpu.FORMAT_BGRA8UNORM, writemask = wgpu.COLOR_WRITE_ALL }
  var buffers = arr 1 wgpu.VertexBufferLayout
  var attrs = arr 1 wgpu.VertexAttribute
  convert = wgpu.device.createrenderpipeline g device wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..0] attrs[0..0] "fs" colors[0..1]
  let layout = wgpu.renderpipeline.getbindgrouplayout g convert 0
  var entries = arr 1 wgpu.BindGroupEntry
  entries[0] = wgpu.BindGroupEntry { binding = 0, textureview = t.view }
  source = wgpu.device.createbindgroup g device layout entries[0..1]
  let texture = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { t.w, t.h, 1 }, wgpu.FORMAT_BGRA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  shown = Target { w = t.w, h = t.h, pitch = t.w * 4, texture = texture, view = wgpu.texture.createview g texture, readback = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 t.w * u64 t.h * 4, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
  wgpu.bindgrouplayout.release g layout
  wgpu.shadermodule.release g module
}

-- The target start was given, as the frame painted left it, converted
-- and read back into px, rows of its width * 4: false when the buffer
-- was not mapped. An error of the device's, as for a size it refuses,
-- is not said here but among the connection's events, which the caller
-- reads.
fn show g ref wgpu.Gpu, px view byte -> bool = {
  use wgpu.renderpass
  let encoder = wgpu.device.createcommandencoder g renderer.device
  var colors = arr 1 wgpu.RenderPassColorAttachment
  colors[0] = wgpu.RenderPassColorAttachment { view = shown.view, loadop = wgpu.LOAD_CLEAR, storeop = wgpu.STORE_STORE }
  let pass = wgpu.commandencoder.beginrenderpass g encoder colors[0..1]
  renderpass.setpipeline g pass convert
  renderpass.setbindgroup g pass 0 source
  renderpass.draw g pass 3 1 0 0
  renderpass.end g pass
  renderpass.release g pass
  copyout g encoder shown px
}

-- Target t as the frame painted left it into px, rows of its pitch:
-- copied to a buffer whose mapped range is px, where the bytes arrive
-- (std.wgpu.buffer.mapasync). Returns once they have, false when they
-- did not.
fn capture g ref wgpu.Gpu, t Target, px view byte -> bool = copyout g (wgpu.device.createcommandencoder g renderer.device) t px

fn copyout g ref wgpu.Gpu, encoder wgpu.CommandEncoder, t Target, px view byte -> bool = {
  wgpu.commandencoder.copytexturetobuffer g encoder wgpu.TexelCopyTextureInfo { texture = t.texture } wgpu.TexelCopyBufferInfo { t.readback, 0, t.pitch, t.h } wgpu.Extent3D { t.w, t.h, 1 }
  let commands = wgpu.commandencoder.finish g encoder
  wgpu.queue.submit g renderer.queue commands
  wgpu.commandbuffer.release g commands
  wgpu.commandencoder.release g encoder
  let size = int t.pitch * int t.h
  let came = wgpu.buffer.mapasync g t.readback wgpu.MAP_READ 0 (u64 size) px[0..size]
  wgpu.buffer.unmap g t.readback
  came
}
