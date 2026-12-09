-- tests.uipicture: the read back by which a picture a program draws
-- with its own GPU device is to become the bytes a picture is sent
-- with (std.ui.picture.send; docs/ui_plan.md 3.6). A texture of 64 by
-- 32 written with a pattern in which no two rows and no two pixels of
-- a row are the same is read back as those bytes, rows top down with
-- nothing between them; cleared to a color by a render pass it is read
-- back as that color; and what a read back and the hash a picture is
-- named by cost at two sizes.
-- Drawn, drawn and pixels are this program's and not the kit's: no
-- program of the kit can call them until a client of a compositor has
-- a GPU stream (docs/home.md 5, "Pictures"). This program is the GPU
-- cell's client and has no compositor.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/uipicture.g.bin
-- run: uipicture: a texture written with 2048 pixels, no two of a row and no two rows the same, was read back as those bytes, rows top down, four bytes a pixel and nothing between rows; cleared to a color it was that color at every pixel, and another color the next time
-- run: uipicture: a picture of 512 by 512, <n> bytes, was read back in <n> us the first time and <n> at the least of five, and hashed in <n> us; one of 2560 by 1600, <n> bytes, in <n> us, <n> and <n> us
fn main = std.wgpu.run { g => test g }

const W int = 64
const H int = 32

global px arr 8192 byte
global pattern arr 8192 byte

-- A picture the program draws with its own GPU device (std.wgpu): a
-- texture of w by h pixels it renders into (view), read back (pixels)
-- as the bytes a picture is sent with. device and queue are the
-- program's. w is a multiple of 64, since a row read back is a
-- multiple of 256 bytes, and neither side is 0. What is rendered is
-- what std.ui.picture.send takes: straight alpha, Display P3 by the
-- sRGB curve.
type Drawn = rec
  w int,
  h int,
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  texture std.wgpu.Texture,
  view std.wgpu.TextureView,
  readback std.wgpu.Buffer

fn drawn g ref std.wgpu.Gpu, device std.wgpu.Device, queue std.wgpu.Queue, w int, h int -> Drawn = {
  use std.wgpu
  if w <= 0 || h <= 0 || w % 64 != 0 then panic "uipicture: FAILED: a picture drawn with the GPU is a multiple of 64 pixels wide, and neither side 0\n"
  let texture = wgpu.device.createtexture g device wgpu.TextureDescriptor { wgpu.Extent3D { u32 w, u32 h, 1 }, wgpu.FORMAT_RGBA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC + wgpu.TEXTURE_COPY_DST }
  Drawn { w = w, h = h, device = device, queue = queue, texture = texture, view = wgpu.texture.createview g texture, readback = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 (w * h * 4), wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
}

-- d's pixels as the program rendered them, into into, d.w * d.h * 4
-- bytes: rows top down, red, green, blue and alpha. False when the
-- buffer was not mapped.
fn pixels g ref std.wgpu.Gpu, d ref Drawn, into view byte -> bool = {
  use std.wgpu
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
fn drop g ref std.wgpu.Gpu, d Drawn = {
  std.wgpu.buffer.release g d.readback
  std.wgpu.textureview.release g d.view
  std.wgpu.texture.release g d.texture
}

fn test g ref std.wgpu.Gpu = {
  use std.wgpu
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  if adapter.backend == wgpu.BACKEND_NULL then {
    print "uipicture: not checked: the adapter draws nothing\n"
    return
  }
  var d = drawn g device queue W H
  for y in 0..H {
    for x in 0..W {
      let i = (y * W + x) * 4
      pattern[i] = byte (x * 4)
      pattern[i + 1] = byte (y * 8)
      pattern[i + 2] = byte ((x * 7 + y * 13) % 256)
      pattern[i + 3] = byte (255 - y)
    }
  }
  wgpu.queue.writetexture g queue wgpu.TexelCopyTextureInfo { texture = d.texture } pattern[0..W * H * 4] wgpu.TexelCopyBufferLayout { 0, u32 (W * 4) } wgpu.Extent3D { u32 W, u32 H, 1 }
  if !pixels g (ref d) px[0..W * H * 4] then panic "uipicture: FAILED: the pixels were not read back\n"
  for i in 0..W * H * 4 {
    if px[i] != pattern[i] then {
      print "uipicture: FAILED: byte " i " of pixel " (i / 4 % W) ", " (i / 4 / W) " read back is " px[i] " and was written " pattern[i] "\n"
      panic "uipicture: FAILED: a texture was not read back as it was written\n"
    }
  }
  clear g d 1 0 0
  if !pixels g (ref d) px[0..W * H * 4] then panic "uipicture: FAILED: the pixels were not read back\n"
  assert all 255 0 0
  clear g d 0 0.2 1
  if !pixels g (ref d) px[0..W * H * 4] then panic "uipicture: FAILED: the pixels were not read back\n"
  assert all 0 51 255
  drop g d
  print "uipicture: a texture written with " (W * H) " pixels, no two of a row and no two rows the same, was read back as those bytes, rows top down, four bytes a pixel and nothing between rows; cleared to a color it was that color at every pixel, and another color the next time\n"
  let first, least, hashed = cost g device queue 512 512
  let first2, least2, hashed2 = cost g device queue 2560 1600
  print "uipicture: a picture of 512 by 512, " (512 * 512 * 4) " bytes, was read back in " first " us the first time and " least " at the least of five, and hashed in " hashed " us; one of 2560 by 1600, " (2560 * 1600 * 4) " bytes, in " first2 " us, " least2 " and " hashed2 " us\n"
}

-- What a picture of w by h drawn with the GPU costs its program each
-- time it is sent (docs/measurements/ui-pictures.md): the read back,
-- the first and the least of five, and the hash it is named by, the
-- least of five, in microseconds. Each of the five is the same bytes,
-- by its hash.
fn cost g ref std.wgpu.Gpu, device std.wgpu.Device, queue std.wgpu.Queue, w int, h int -> int, int, int = {
  let size = w * h * 4
  let object = try memcreate ((size + 4095) / 4096 * 4096)
  let into = try map object
  var d = drawn g device queue w h
  clear g d 0 0.2 1
  var first = 0
  var least = 0
  var hashed = 0
  var named = arr 32 byte
  for i in 0..5 {
    var t0 = cpuTicks ()
    if !pixels g (ref d) into[0..size] then panic "uipicture: FAILED: the pixels were not read back\n"
    var us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    if i == 0 then first = us
    if i == 0 || us < least then least = us
    t0 = cpuTicks ()
    let name = sha256 into[0..size]
    us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    if i == 0 || us < hashed then hashed = us
    if i == 0 then named = name
    assert std.scene.samename name named
  }
  assert into[0] == 0 && into[1] == 51 && into[2] == 255 && into[size - 4] == 0 && into[size - 1] == 255
  drop g d
  first, least, hashed
}

-- d's texture cleared to that color, opaque.
fn clear g ref std.wgpu.Gpu, d Drawn, r float, green float, b float = {
  use std.wgpu
  let encoder = wgpu.device.createcommandencoder g d.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { d.view, wgpu.Color { r, green, b, 1.0 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  wgpu.renderpass.end g pass
  let commands = wgpu.commandencoder.finish g encoder
  wgpu.queue.submit g d.queue commands
  wgpu.commandbuffer.release g commands
  wgpu.renderpass.release g pass
  wgpu.commandencoder.release g encoder
}

-- Whether every pixel read back is that color, opaque.
fn all r byte, green byte, b byte -> bool = {
  for i in 0..W * H {
    if px[i * 4] != r || px[i * 4 + 1] != green || px[i * 4 + 2] != b || px[i * 4 + 3] != 255 then return false
  }
  true
}
