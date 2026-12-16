-- tests.readback: the read back by which an image a program draws
-- with its own GPU device is to become the bytes an image is sent
-- with (std.ui.image.send; docs/scene.md 3.6). A texture of 64 by
-- 32 written with a pattern in which no two rows and no two pixels of
-- a row are the same is read back as those bytes, rows top down with
-- nothing between them; cleared to a color by a render pass it is read
-- back as that color; and what a read back and the hash an image is
-- named by cost at two sizes.
-- Drawn, drawn and pixels are the kit's (std.ui.image), which a
-- client of a compositor calls with the GPU stream the compositor
-- vouched for (sys.ui_gallery). This program is the GPU cell's client
-- and has no compositor.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/readback.g.bin
-- run: readback: a texture written with 2048 pixels, no two of a row and no two rows the same, was read back as those bytes, rows top down, four bytes a pixel and nothing between rows; cleared to a color it was that color at every pixel, and another color the next time
-- run: readback: an image of 512 by 512, <n> bytes, was read back in <n> us the first time and <n> at the least of five, and hashed in <n> us; one of 2560 by 1600, <n> bytes, in <n> us, <n> and <n> us
fn main startup cap Mailbox = std.wgpu.run startup { g => test g }

const W int = 64
const H int = 32

global px arr 8192 byte
global pattern arr 8192 byte

fn test g ref std.wgpu.Gpu = {
  use std.ui.image std.wgpu
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  if adapter.backend == wgpu.BACKEND_NULL then {
    print "readback: not checked: the adapter draws nothing\n"
    return
  }
  var d = image.drawn g device queue W H
  for y in 0..H {
    for x in 0..W {
      let i = (y * W + x) * 4
      pattern[i] = byte (x * 4)
      pattern[i + 1] = byte (y * 8)
      pattern[i + 2] = byte ((x * 7 + y * 13) % 256)
      pattern[i + 3] = byte (255 - y)
    }
  }
  wgpu.queue.writetexture g queue { texture = d.texture } pattern[0..W * H * 4] wgpu.TexelCopyBufferLayout { 0, u32 (W * 4) } wgpu.Extent3D { u32 W, u32 H, 1 }
  if !image.pixels g (ref d) px[0..W * H * 4] then panic "readback: FAILED: the pixels were not read back\n"
  for i in 0..W * H * 4 {
    if px[i] != pattern[i] then {
      print "readback: FAILED: byte " i " of pixel " (i / 4 % W) ", " (i / 4 / W) " read back is " px[i] " and was written " pattern[i] "\n"
      panic "readback: FAILED: a texture was not read back as it was written\n"
    }
  }
  clear g d 1 0 0
  if !image.pixels g (ref d) px[0..W * H * 4] then panic "readback: FAILED: the pixels were not read back\n"
  assert all 255 0 0
  clear g d 0 0.2 1
  if !image.pixels g (ref d) px[0..W * H * 4] then panic "readback: FAILED: the pixels were not read back\n"
  assert all 0 51 255
  image.discard g d
  print "readback: a texture written with " (W * H) " pixels, no two of a row and no two rows the same, was read back as those bytes, rows top down, four bytes a pixel and nothing between rows; cleared to a color it was that color at every pixel, and another color the next time\n"
  let first, least, hashed = cost g device queue 512 512
  let first2, least2, hashed2 = cost g device queue 2560 1600
  print "readback: an image of 512 by 512, " (512 * 512 * 4) " bytes, was read back in " first " us the first time and " least " at the least of five, and hashed in " hashed " us; one of 2560 by 1600, " (2560 * 1600 * 4) " bytes, in " first2 " us, " least2 " and " hashed2 " us\n"
}

-- What an image of w by h drawn with the GPU costs its program each
-- time it is sent (docs/measurements/ui-images.md): the read back,
-- the first and the least of five, and the hash it is named by, the
-- least of five, in microseconds. Each of the five is the same bytes,
-- by its hash.
fn cost g ref std.wgpu.Gpu, device std.wgpu.Device, queue std.wgpu.Queue, w int, h int -> int, int, int = {
  use std.ui.image
  let size = w * h * 4
  let object = try memcreate ((size + 4095) / 4096 * 4096)
  let into = try map object
  var d = image.drawn g device queue w h
  clear g d 0 0.2 1
  var first = 0
  var least = 0
  var hashed = 0
  var named = arr 32 byte
  for i in 0..5 {
    var t0 = cpuTicks ()
    if !image.pixels g (ref d) into[0..size] then panic "readback: FAILED: the pixels were not read back\n"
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
  image.discard g d
  first, least, hashed
}

-- d's texture cleared to that color, opaque.
fn clear g ref std.wgpu.Gpu, d std.ui.image.Drawn, r float, green float, b float = {
  use std.wgpu
  let encoder = wgpu.device.createcommandencoder g d.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { d.view, wgpu.Color { r, green, b, 1.0 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g encoder attachments[0..1]
  wgpu.render_pass.end g pass
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g d.queue commands
  wgpu.command_buffer.release g commands
  wgpu.render_pass.release g pass
  wgpu.command_encoder.release g encoder
}

-- Whether every pixel read back is that color, opaque.
fn all r byte, green byte, b byte -> bool = {
  for i in 0..W * H {
    if px[i * 4] != r || px[i * 4 + 1] != green || px[i * 4 + 2] != b || px[i * 4 + 3] != 255 then return false
  }
  true
}
