-- wgpu.surface: GPUCanvasContext's methods, by the names webgpu.h gives a
-- WGPUSurface's: the window's surface, which wgpu.runsurface gives a
-- program (docs/m7.md 6).

-- SurfaceConfigureTransfer and WGPUSurfaceConfigurationTransfer: the
-- surface's textures from here on, as config says. A configure takes
-- away the drawable a tick said was there, so a program asks for a tick
-- after it and draws at one that says a drawable (wgpu.tick), which
-- lets go of one asked for before: one that has not come yet, and one
-- that came and the program has not read (wgpu.ticked).
fn configure g ref Gpu, surface Surface, config SurfaceConfiguration = {
  room 64;
  g.surfacedevice = config.device.id;
  g.stale = g.asked || g.ticked;
  let usage = if config.usage == 0 then TEXTURE_RENDER_ATTACHMENT else config.usage;
  put Head { 64, CMD_SURFACE_CONFIGURE, surface.id } 16;
  put SurfaceConfigDesc { device = config.device.id, format = config.format, usage = usage, width = config.width, height = config.height, alphamode = config.alphamode, presentmode = config.presentmode } 48;
};

-- SurfaceGetCurrentTextureTransfer: the texture of the frame the program
-- draws next, which it presents with present and releases after. With
-- no drawable there, as at a tick that said none, it is one that Dawn
-- refuses, with an error for each thing made of it. The surface has to
-- be configured first: the command names the device it was configured
-- with.
fn getcurrenttexture g ref Gpu, surface Surface -> Texture = {
  if g.surfacedevice == 0 then fail "getcurrenttexture of a surface not configured";
  room 32;
  let h = newid g OBJ_TEXTURE;
  put GetCurrentTexture { 32, CMD_SURFACE_GET_CURRENT_TEXTURE, surface.id, g.surfacedevice, h } 28;
  Texture { h.id };
};

-- SurfacePresentTransfer: the frame drawn on the texture
-- getcurrenttexture gave goes to the screen, and the batch with it. The
-- frame is counted, as vzrun counts the presents it serves: a tick is of
-- the frame after this one only when it says this count (wgpu.ticked).
fn present g ref Gpu, surface Surface = {
  room 16;
  put Head { 16, CMD_SURFACE_PRESENT, surface.id } 16;
  g.presents = if g.presents == 0xffffffff then 0 else g.presents + 1;
  flush g;
};
