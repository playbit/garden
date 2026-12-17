-- std.wgpu.surface: GPUCanvasContext's methods, by the names webgpu.h gives a
-- WGPUSurface's: the window's surface, which std.wgpu.runsurface gives a
-- program (docs/m7.md 6).

fn supports window Window, mode PresentationMode -> bool = window.modes & u32 mode != 0

-- Render pipelines targeting this mode use the same format as the drawable.
fn format mode PresentationMode -> u32 = match mode {
  SdrSrgb => FORMAT_BGRA8UNORM
  EdrLinearP3 | EdrP3 => FORMAT_RGBA16FLOAT
}

-- Only SurfaceConfigure distinguishes encoded P3 from linear P3.
-- GPU_SURFACE_FORMAT_EDR_P3 in cell/gpu.h.
const SURFACE_FORMAT_EDR_P3 u32 = 0x47440001

-- SurfaceConfigureTransfer and WGPUSurfaceConfigurationTransfer: the
-- surface's textures from here on, as config says. A configure takes
-- away the drawable a tick said was there, so a program asks for a tick
-- after it and draws at one that says a drawable (std.wgpu.tick), which
-- lets go of one asked for before: one that has not come yet, and one
-- that came and the program has not read (std.wgpu.ticked).
fn configure g ref Gpu, surface Surface, config SurfaceConfiguration = {
  if !supports g.window config.mode then fail "the surface does not support this presentation mode"
  room 64
  g.surfacedevice = config.device.id
  g.stale = g.asked || g.ticked
  let usage = if config.usage == 0 then TEXTURE_RENDER_ATTACHMENT else config.usage
  let wireformat = if config.mode == EdrP3 then SURFACE_FORMAT_EDR_P3 else format config.mode
  put Head { 64, CmdSurfaceConfigure, surface.id } 16
  put SurfaceConfigDesc { device = config.device.id, format = wireformat, usage = usage, width = config.width, height = config.height, alphamode = config.alphamode, presentmode = config.presentmode } 48
}

-- SurfaceGetCurrentTextureTransfer: the texture of the frame the program
-- draws next, which it presents with present and releases after. With
-- no drawable there, as at a tick that said none, it is one that Dawn
-- refuses, with an error for each thing made of it. The surface has to
-- be configured first: the command names the device it was configured
-- with.
fn getcurrenttexture g ref Gpu, surface Surface -> Texture = {
  if g.surfacedevice == 0 then fail "getcurrenttexture of a surface not configured"
  room 32
  let h = newid g ObjTexture
  put GetCurrentTexture { 32, CmdSurfaceGetCurrentTexture, surface.id, g.surfacedevice, h } 28
  Texture { h.id }
}

-- SurfacePresentTransfer: the frame drawn on the texture
-- getcurrenttexture gave goes to the screen, and the batch with it. The
-- frame is counted, as vzrun counts the presents it serves: a tick is of
-- the frame after this one only when it says this count (std.wgpu.ticked).
fn present g ref Gpu, surface Surface = {
  room 16
  put Head { 16, CmdSurfacePresent, surface.id } 16
  g.presents = if g.presents == 0xffffffff then 0 else g.presents + 1
  flush g
}
