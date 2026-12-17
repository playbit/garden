-- sys.desktop.gpu: the compositor's renderer on the GPU (docs/m7.md
-- 7), through wgpu. A box, a glyph of a
-- text and the cursor are each a quad, an instance of 128 bytes in one
-- vertex buffer, back to front in the order of the tree's walk, blended
-- over what is there as a color already multiplied by its alpha is. The
-- walk cuts each quad to its rectangular clip as it writes it, so a clip
-- never ends a draw: the draws of a frame are split only where the
-- texture changes. A rounded clip, a CELL node's corners, is a number in
-- the instance, and the shader finds how much of each pixel it leaves.
--
-- Positions are binary32 units. The shader finds how much of each pixel
-- a box and its border cover, and for an image takes the mean of the
-- texels each pixel covers. SDR textures use the Display P3 transfer
-- curve and are linearized by the texture load. HDR texels and scene
-- colors are already linear P3. Premultiply each sample before the
-- weighted sum. Encode straight color and premultiply for blending.
-- An encoded P3 drawable is itself the blending target. Resolve to
-- linear P3 only for a linear surface, the memory Display or a capture.
--
-- A resource becomes a texture once for each client that sent it, from
-- that client's own object, before the first frame after its hash was
-- checked (std.scene.store.sync), and the texture goes with the client
-- or the resource.
-- A client's nodes read its own texture: what a client writes into its
-- object after the hash was checked changes no other client's tile, and
-- its own not at all, the texture having the bytes as they were. The
-- instances of a frame go to the buffer INSTANCES at a time, each such
-- part a submit of its own, so that a frame of any size is drawn from a
-- buffer of one size: the walk stops where the buffer has no room for
-- the next node and goes on from there after the part is drawn (fill).
-- So only frame sends anything while a frame is drawn, through
-- std.scene.store.draw and std.paint, and the walk and what it calls are
-- plain functions.
--
-- With a window the target is the window's surface (docs/m7.md 6),
-- configured at the size the window has in the screen's pixels, whatever
-- that becomes (fit). A unit of the scene is the display's scale in
-- pixels each way, 0.5 to 4 by halves (sys.desktop, halves), which
-- starts as the screen's pixels to a point, so that the picture is the
-- size the Mac's own programs have theirs: both stages multiply by it.
-- Without a surface the target is a linear P3 texture of the Display's
-- size. A final pass converts it to the Display's SDR frame buffer.
-- The inspector reads the linear texture at one pixel per scene unit.
-- Other scales and the window's surface use a separate texture for the
-- picture (cell/scene.h, "The picture").
--
-- An error of the device's is this renderer's own, since it sends
-- nothing a client chose but numbers it has checked: it is printed, and
-- ends the compositor, as the device's loss does.

-- What a frame is drawn with, made once: ids, which name the objects on
-- the wire, and no handles. width, height and scale are what the
-- window's surface, onsurface, was last fitted to (fit).
type Scene = rec
  onsurface bool,
  fitted bool,
  encoded bool,
  width u32,
  height u32,
  scale u32,
  surface std.wgpu.Surface,
  device std.wgpu.Device,
  cursor std.paint.Texture,
  ink std.paint.Texture,
  inkw u32,
  inkh u32

global scene Scene = Scene { }

-- The renderer's own targets (std.paint.sdr.Target), each made at its
-- first use and anew at another size (maketarget). DisplayTarget's is the
-- Display's size, without a window, which a frame is drawn into at the
-- display's scale; PictureTarget's the display's size in units, a pixel a
-- unit, for the tree object's picture (sys.desktop, takepicture).
-- frame draws onto one of them or onto SurfaceTarget, the window's.
global targets arr 2 std.paint.sdr.Target = arr 2 std.paint.sdr.Target

type TargetKind = enum#u32 DisplayTarget#0 | PictureTarget#1 | SurfaceTarget#2

-- The device, the pipeline, the buffers, the cursor's texture and the
-- target: the window's surface when there is one, s, which fit
-- configures, else a texture of the Display's size and the buffer it is
-- read back through.
fn start g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  use std.wgpu std.paint
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  scene = Scene { device = device }
  paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
  if let surface = s then {
    scene.onsurface = true
    scene.surface = surface
  } else {
    maketarget g DisplayTarget (u32 displayw) (u32 displayh)
    paint.sdr.start g targets[int (u32 DisplayTarget)]
  }
  var arrow = arr 836 byte
  let shape = CURSOR
  for i in 0..209 {
    if shape[i] != 32 then {
      let v = if shape[i] == 35 then byte 0 else byte 255
      arrow[4 * i] = v
      arrow[4 * i + 1] = v
      arrow[4 * i + 2] = v
      arrow[4 * i + 3] = 255
    }
  }
  scene.cursor = paint.picture g 11 19 wgpu.FORMAT_RGBA8UNORM_SRGB arrow[0..836]
}

-- The surface fitted to the window: its size in pixels and the screen's
-- pixels to a point as vzrun last said them (g.window), the surface
-- configured anew at that size when it is another, as after a window was
-- resized or moved to another screen. Nothing without a surface, whose
-- target start made, and nothing while the display sleeps: a size said
-- then is the wake's (cell/gpu.h). True when the surface was fitted: the
-- scene's size in units is then width and height divided by scale.
-- A top-level blend or blur samples the frame drawn so far.
-- The transfer curve applies to straight color. Keep alpha for the
-- system to decode partially covered pixels over the black window.
fn fit g ref std.wgpu.Gpu -> bool = {
  use std.wgpu
  if !scene.onsurface || g.window.asleep then return false
  let w = g.window.width
  let h = g.window.height
  let scale = g.window.scale
  if scene.fitted && w == scene.width && h == scene.height && scale == scene.scale then return false
  scene.encoded = wgpu.surface.supports g.window wgpu.EdrP3
  let mode = if scene.encoded then wgpu.EdrP3 else wgpu.EdrLinearP3
  let usage = wgpu.TEXTURE_RENDER_ATTACHMENT + (if scene.encoded then wgpu.TEXTURE_TEXTURE_BINDING else 0)
  let alpha = if scene.encoded then wgpu.ALPHA_PREMULTIPLIED else wgpu.ALPHA_OPAQUE
  wgpu.surface.configure g scene.surface wgpu.SurfaceConfiguration { scene.device, mode, usage, w, h, alpha, wgpu.PRESENT_FIFO }
  scene.fitted = true
  scene.width = w
  scene.height = h
  scene.scale = scale
  true
}

-- The renderer's own target of a kind, w by h pixels: made when there is
-- none of that size, the one before released.
fn maketarget g ref std.wgpu.Gpu, kind TargetKind, w u32, h u32 = {
  let t = int (u32 kind)
  if targets[t].w == w && targets[t].h == h then return
  if targets[t].w != 0 then std.paint.sdr.release g targets[t]
  targets[t] = std.paint.sdr.target g w h
}

-- Frame f onto a target: the scenes' rows (std.scene.store.draw), then
-- the cursor, and the last part. Onto SurfaceTarget the target is the
-- texture of this tick's drawable, which the compositor draws at a tick
-- that says one is there (docs/m7.md 6), and the frame is presented;
-- onto DisplayTarget or PictureTarget it is the renderer's own, for
-- capture, at the display's scale or a pixel a unit. The uniform says
-- which.
fn frame g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, f ref std.scene.host.Snapshot, onto TargetKind = {
  use std.paint std.wgpu
  let tosurface = onto == SurfaceTarget
  let t = int (u32 onto)
  let s = if tosurface then paint.Screen { f32 scene.width, f32 scene.height, f.frame.scale } else paint.Screen { f32 targets[t].w, f32 targets[t].h, (if onto == PictureTarget then 1 else f.frame.scale) }
  var texture = wgpu.Texture { }
  var view = if tosurface then wgpu.TextureView { } else targets[t].view
  if tosurface then {
    texture = wgpu.surface.getcurrenttexture g scene.surface
    view = wgpu.texture.createview g texture
  }
  let direct = tosurface && scene.encoded
  if !direct && (scene.inkw != u32 s.w || scene.inkh != u32 s.h) then {
    if scene.inkw != 0 then paint.release g scene.ink
    scene.inkw = u32 s.w
    scene.inkh = u32 s.h
    scene.ink = paint.target g scene.inkw scene.inkh
  }
  let ink = if direct then view else scene.ink.view
  std.scene.store.draw g fonts f.frame s ink
  if f.cursor then {
    if !paint.room 1 then paint.part g ink
    paint.image paint.Clip { 0, 0, f32 f.w, f32 f.h, 0 } { x = f.px, y = f.py, w = 11, h = 19 } paint.Source { 0, 0, 11, 19 } scene.cursor.group 0
  }
  paint.part g ink
  if !direct then paint.present g scene.ink view
  if tosurface then {
    wgpu.texture_view.release g view
    wgpu.surface.present g scene.surface
    wgpu.texture.release g texture
  }
}

-- What the device said: nothing, or the compositor ends.
fn said g ref std.wgpu.Gpu = select {
  recv g.events message => {
    let e = try message
    print "compositor: FAILED: the GPU's device: "
    std.wgpu.say e
    exit 1
  }
  default => { }
}
