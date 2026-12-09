-- std.ui.image: an image of the program's own in a description: its
-- pixels sent to the compositor once (send), shown in as many boxes as
-- name it (draw), and let go when the program shows it no more
-- (release). An image that changes is a new one each time: send the
-- new, describe it, let the old go.
-- An image is its bytes. The same bytes sent again are the image
-- that was sent, by the same name, and one release lets it go however
-- often it was sent: a program that sends an image in another's
-- place lets the other go only if the two differ
-- (std.scene.samename), as the gallery does.
-- The compositor holds 64 MiB of a program's images, the old one's
-- too until the frame that shows the new one: an image of more than
-- half of that is let go and shown no more before the next is sent.
-- Each send and each release is a message on the scene's channel,
-- which holds 16 the compositor has not taken, and neither waits for
-- room: more than that in one turn ends the program.

-- An image sent: the name the compositor knows it by, the hash of its
-- bytes, and its size in pixels.
type Image = rec name arr 32 byte, w int, h int

-- The w by h pixels at the start of px, the bytes of object: rows top
-- down with nothing between them, four bytes a pixel, red, green, blue
-- and alpha, straight Display P3 by the sRGB curve (cell/scene.h,
-- SCENE_FORMAT_RGBA8). The compositor has the object from here and
-- reads it when it next draws, so the bytes stay as they are until
-- the image is let go and the frame of a present after that has
-- come.
fn send ch wchan scene.Msg, object cap Memory, px view byte, w int, h int -> Image = {
  let size = w * h * 4
  let desc = scene.Resource { kind = scene.ImageResource, w = u32 w, h = u32 h, format = scene.FORMAT_RGBA8, size = u64 size, hash = sha256 px[0..size] }
  Image { sendasset ch Asset { desc, object }, w, h }
}

-- The compositor keeps image p no longer than the nodes that show it
-- now (cell/scene.h, SCENE_MSG_RELEASE). No description from here may
-- draw it: a kept block that does is to be described again first. An
-- image let go twice, or one never sent, is refused, which ends the
-- program.
fn release ch wchan scene.Msg, p Image = try sendraw ch (encode scene.Up { kind = scene.MsgRelease, resource = scene.Resource { hash = p.name } }) None

-- Image p, the whole of it, in a box of w by h units of the box
-- described now. p is one that was sent and not let go since: the
-- compositor refuses a node that names any other, which ends the
-- program.
fn draw p Image, w int, h int = {
  let i = add ImageElement
  if i < 0 then return
  els[i].resource = p.name
  els[i].srcw = p.w
  els[i].srch = p.h
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
}

-- A GPU stream of the program's own (docs/m7.md 4), with which it
-- draws what it sends as an image. The compositor vouches for the
-- program to the gpu cell, which makes the stream and answers on a
-- channel this message brings (cell/scene.h, SCENE_MSG_GPU): the
-- answer's two ends go to std.wgpu.connect, and the program is the gpu
-- cell's client from then on. With no stream the answer has neither
-- end and the reason: the compositor has no gpu cell to ask, the
-- program asked before, since a client has one stream in its life, or
-- every stream of the gpu cell is taken. Ask before the first frame:
-- what the compositor sends meanwhile waits unread.
fn gpu ch wchan scene.Msg -> wgpu.Grant = {
  let reply, answer = channel wgpu.Grant 1
  if sendraw ch (encode scene.Up { kind = scene.MsgGpu, replytag = 1 }) reply then {
    if let grant = recv answer then return grant
  }
  wgpu.Grant { reason = wgpu.GONE_NO_SERVICE }
}

-- An image the program draws with its own GPU device (gpu, std.wgpu):
-- a texture of w by h pixels it renders into (view), read back (pixels)
-- as the bytes an image is sent with (send). device and queue are the
-- program's. w is a multiple of 64, since a row read back is a
-- multiple of 256 bytes, and neither side is 0. What is rendered is
-- what send takes: straight alpha, Display P3 by the
-- sRGB curve.
type Drawn = rec
  w int,
  h int,
  device wgpu.Device,
  queue wgpu.Queue,
  texture wgpu.Texture,
  view wgpu.TextureView,
  readback wgpu.Buffer

fn drawn g ref wgpu.Gpu, device wgpu.Device, queue wgpu.Queue, w int, h int -> Drawn = {
  if w <= 0 || h <= 0 || w % 64 != 0 then panic "ui: FAILED: an image drawn with the GPU is a multiple of 64 pixels wide, and neither side 0\n"
  let texture = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { u32 w, u32 h, 1 }, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC + wgpu.TEXTURE_COPY_DST }
  Drawn { w = w, h = h, device = device, queue = queue, texture = texture, view = wgpu.texture.createview g texture, readback = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 (w * h * 4), wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
}

-- d's pixels as the program rendered them, into into, d.w * d.h * 4
-- bytes: rows top down, red, green, blue and alpha. False when the
-- buffer was not mapped.
fn pixels g ref wgpu.Gpu, d ref Drawn, into view byte -> bool = {
  let encoder = wgpu.device.createcommandencoder g d.device
  wgpu.commandencoder.copytexturetobuffer g encoder wgpu.TexelCopyTextureInfo { texture = d.texture } wgpu.TexelCopyBufferInfo { d.readback, 0, u32 (d.w * 4), u32 d.h } wgpu.Extent3D { u32 d.w, u32 d.h, 1 }
  let commands = wgpu.commandencoder.finish g encoder
  wgpu.queue.submit g d.queue commands
  wgpu.commandbuffer.release g commands
  wgpu.commandencoder.release g encoder
  let size = d.w * d.h * 4
  let came = wgpu.buffer.mapasync g d.readback wgpu.MAP_READ 0 (u64 size) into[0..size]
  wgpu.buffer.unmap g d.readback
  came
}

-- d's texture, its view and its buffer given back.
fn discard g ref wgpu.Gpu, d Drawn = {
  wgpu.buffer.release g d.readback
  wgpu.textureview.release g d.view
  wgpu.texture.release g d.texture
}
