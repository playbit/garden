-- tests.uipicture: a picture a program draws with its own GPU device
-- (std.ui.picture.drawn, pixels): a texture of 64 by 32 cleared to a
-- color and read back as the bytes a picture is sent with, rows with
-- nothing between them, and what a read back and the hash a picture is
-- named by cost at two sizes. This program is the GPU cell's client and
-- has no compositor: a client of a compositor has no GPU stream yet
-- (docs/ui_plan.md 3.6).
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/uipicture.g.bin
-- run: uipicture: a texture cleared to a color was that color at every one of its 2048 pixels read back, four bytes each and nothing between rows, and another color the next time
-- run: uipicture: a picture of 512 by 512, <n> bytes, was read back in <n> us the first time and <n> at the least of five, and hashed in <n> us; one of 2560 by 1600, <n> bytes, in <n> us, <n> and <n> us
fn main = std.wgpu.run { g => test g }

const W int = 64
const H int = 32

global px arr 8192 byte

fn test g ref std.wgpu.Gpu = {
  use std.wgpu std.ui
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  if adapter.backend == wgpu.BACKEND_NULL then {
    print "uipicture: not checked: the adapter draws nothing\n"
    return
  }
  var d = ui.picture.drawn g device queue W H
  clear g d 1 0 0
  if !ui.picture.pixels g (ref d) px[0..W * H * 4] then panic "uipicture: FAILED: the pixels were not read back\n"
  assert all 255 0 0
  clear g d 0 0.2 1
  if !ui.picture.pixels g (ref d) px[0..W * H * 4] then panic "uipicture: FAILED: the pixels were not read back\n"
  assert all 0 51 255
  print "uipicture: a texture cleared to a color was that color at every one of its " (W * H) " pixels read back, four bytes each and nothing between rows, and another color the next time\n"
  let first, least, hashed = cost g device queue 512 512
  let first2, least2, hashed2 = cost g device queue 2560 1600
  print "uipicture: a picture of 512 by 512, " (512 * 512 * 4) " bytes, was read back in " first " us the first time and " least " at the least of five, and hashed in " hashed " us; one of 2560 by 1600, " (2560 * 1600 * 4) " bytes, in " first2 " us, " least2 " and " hashed2 " us\n"
}

-- What a picture of w by h drawn with the GPU costs its program each
-- time it is sent (docs/measurements/ui-pictures.md): the read back,
-- the first and the least of five, and the hash it is named by, the
-- least of five, in microseconds.
fn cost g ref std.wgpu.Gpu, device std.wgpu.Device, queue std.wgpu.Queue, w int, h int -> int, int, int = {
  let size = w * h * 4
  let object = try memcreate ((size + 4095) / 4096 * 4096)
  let into = try map object
  var d = std.ui.picture.drawn g device queue w h
  clear g d 0 0.2 1
  var first = 0
  var least = 0
  var hashed = 0
  for i in 0..5 {
    var t0 = cpuTicks ()
    if !std.ui.picture.pixels g (ref d) into[0..size] then panic "uipicture: FAILED: the pixels were not read back\n"
    var us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    if i == 0 then first = us
    if i == 0 || us < least then least = us
    t0 = cpuTicks ()
    let name = sha256 into[0..size]
    us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    if i == 0 || us < hashed then hashed = us
    assert name[0] != 0 || name[1] != 0 || into[size - 1] == 255
  }
  assert into[0] == 0 && into[1] == 51 && into[2] == 255 && into[size - 4] == 0 && into[size - 1] == 255
  first, least, hashed
}

-- d's texture cleared to that color, opaque.
fn clear g ref std.wgpu.Gpu, d std.ui.picture.Drawn, r float, green float, b float = {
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
