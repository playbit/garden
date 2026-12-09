-- std.ui.picture: an image of the program's own in a description: its
-- pixels sent to the compositor once (send), shown in as many boxes as
-- name it (draw), and let go when the program shows it no more
-- (release). A picture that changes is a new one each time: send the
-- new, describe it, let the old go.
-- Each send and each release is a message on the scene's channel,
-- which holds 16 the compositor has not taken, and neither waits for
-- room: more than that in one turn ends the program.

-- A picture sent: the name the compositor knows it by, the hash of its
-- bytes, and its size in pixels.
type Picture = rec name arr 32 byte, w int, h int

-- The w by h pixels at the start of px, the bytes of object: rows top
-- down with nothing between them, four bytes a pixel, red, green, blue
-- and alpha, straight Display P3 by the sRGB curve (cell/scene.h,
-- SCENE_FORMAT_RGBA8). The compositor has the object from here and
-- reads it when it next draws, so the bytes stay as they are until
-- the picture is let go.
fn send ch wchan scene.Msg, object cap Memory, px view byte, w int, h int -> Picture = {
  let size = w * h * 4
  let desc = scene.Resource { kind = scene.ImageResource, w = u32 w, h = u32 h, format = scene.FORMAT_RGBA8, size = u64 size, hash = sha256 px[0..size] }
  Picture { sendasset ch Asset { desc, object }, w, h }
}

-- The compositor keeps picture p no longer than the nodes that show it
-- now (cell/scene.h, SCENE_MSG_RELEASE). No description from here may
-- draw it: a kept block that does is to be described again first.
fn release ch wchan scene.Msg, p Picture = try sendraw ch (encode scene.Up { kind = scene.MsgRelease, resource = scene.Resource { hash = p.name } }) None

-- Picture p, the whole of it, in a box of w by h units of the box
-- described now.
fn draw p Picture, w int, h int = {
  let i = add ImageElement
  if i < 0 then return
  els[i].resource = p.name
  els[i].srcw = p.w
  els[i].srch = p.h
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
}

-- A picture the program draws with its own GPU device (std.wgpu): a
-- texture of w by h pixels it renders into (view), read back (pixels)
-- as the bytes a picture is sent with. The compositor's device and the
-- program's share no texture (docs/ui_plan.md 3.6), so a picture so
-- drawn costs a read back, a hash and a Memory object of the pixels
-- each time it is sent (docs/measurements/ui-pictures.md): it is for a
-- small canvas, sent when what it draws changes and not at every
-- frame. device and queue are the program's. w is a multiple of 64,
-- since a row read back is a multiple of 256 bytes, and neither side
-- is 0.
type Drawn = rec
  w int,
  h int,
  device wgpu.Device,
  queue wgpu.Queue,
  texture wgpu.Texture,
  view wgpu.TextureView,
  readback wgpu.Buffer

fn drawn g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, w int, h int -> Drawn = {
  if w <= 0 || h <= 0 || w % 64 != 0 then panic "ui: FAILED: a picture drawn with the GPU is a multiple of 64 pixels wide, and neither side 0\n"
  let texture = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { u32 w, u32 h, 1 }, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC }
  Drawn { w = w, h = h, device = device, queue = queue, texture = texture, view = wgpu.texture.createview g texture, readback = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 (w * h * 4), wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
}

-- d's pixels as the program rendered them, into px, d.w * d.h * 4
-- bytes: rows top down, red, green, blue and alpha. False when the
-- buffer was not mapped.
fn pixels g ref wgpu.Gpu, d ref Drawn, px view byte -> bool = {
  let encoder = wgpu.device.createcommandencoder g d.device
  wgpu.commandencoder.copytexturetobuffer g encoder wgpu.TexelCopyTextureInfo { texture = d.texture } wgpu.TexelCopyBufferInfo { d.readback, 0, u32 (d.w * 4), u32 d.h } wgpu.Extent3D { u32 d.w, u32 d.h, 1 }
  let commands = wgpu.commandencoder.finish g encoder
  wgpu.queue.submit g d.queue commands
  wgpu.commandbuffer.release g commands
  wgpu.commandencoder.release g encoder
  let size = d.w * d.h * 4
  let came = wgpu.buffer.mapasync g d.readback wgpu.MAP_READ 0 (u64 size) px[0..size]
  wgpu.buffer.unmap g d.readback
  came
}
