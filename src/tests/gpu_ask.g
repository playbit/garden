-- tests.gpu_ask: a GPU stream of a compositor's client (cell/scene.h,
-- SCENE_MSG_GPU; cell/gpu.h, GPU_NOTE_MINT; std.ui.image.gpu), from a
-- client beside the compositor. Once the compositor has answered an
-- INFO, so that the ask waits for none of its start, it asks and is
-- given the two ends of a Channel to the gpu cell, whose client it is
-- from then on, and a second ask is refused by the compositor, since
-- a client has one stream in its life. With its own device it clears
-- a texture of 64 by 32 to a color and reads that color back; it
-- closes its stream, which the gpu cell's log says it heard, sends
-- the bytes as an image, and a frame shows the image with nothing
-- refused. On the same stream the gallery's shader draws the
-- gallery's image to the bytes its fill makes (sys.ui_gallery, paint
-- and fill), which is why the gallery's page shows the same image
-- with a GPU stream and without. Then what the ask and the stream cost
-- (docs/measurements/ui-gpu-stream.md).
--   ./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
--     _build/tests/gpu_ask.g.bin _build/apps/gpu.g.bin
-- run: gpu_ask: a client of the compositor asked for a GPU stream and was given one, and a second ask was refused for reason 1; with its own device it cleared 2048 pixels to a color and read them back as that color; a frame showed them as an image, nothing refused
-- run: gpu_ask: the gallery's shader drew its images 1 to 4 on that stream to the bytes its own fill makes, 163840 an image
-- run: gpu_ask: the ask was answered in <n> us and the second in <n>; the stream's queues, an adapter and a device came in <n> us; the pixels were drawn and read back in <n> us the first time and <n> at the least of five; the gallery's image of 256 by 160 was drawn and read back in <n> us the first time and <n> at the least of four, where its fill takes <n>
const W int = 64

const H int = 32

-- What draws found: the color read back, an adapter that draws
-- nothing, pixels that were not read back, or another color.
const READ int = 1

const NOTHING int = 2
const UNREAD int = 3
const OTHER int = 4

-- The gallery's shader drew other bytes than the gallery's fill makes.
const UNLIKE int = 5

-- What the stream cost, in microseconds: from the connect until the
-- device was there, and a draw with its read back, the first and the
-- least of five. began is the tick the connect began at.
global began int

global setup int
global first int
global least int

-- The gallery's image: its shader's draw with the read back, the
-- first and the least of four, and the least of its fill's four.
global shaderfirst int

global shaderleast int
global fillleast int

-- Microseconds since tick t.
fn since t int -> int = (cpuTicks () - t) * 1000000 / cpuHz ()

fn main startup cap Mailbox = {
  use std.scene sys.ui_gallery std.ui.image
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  var up = false
  while !up { up = try scene.kind (try recv inbox) == scene.MsgInfo }
  var t = cpuTicks ()
  var grant = image.gpu (clone out)
  let asked = since t
  if grant.reason != 0 then {
    print "gpu_ask: FAILED: the ask for a GPU stream was refused for reason " grant.reason "\n"
    panic "gpu_ask: FAILED: no GPU stream\n"
  }
  t = cpuTicks ()
  var again = image.gpu (clone out)
  let refused = since t
  if again.reason != std.wgpu.GONE_NO_SERVICE then panic "gpu_ask: FAILED: a second ask for a GPU stream was not refused\n"
  if let _ = again.tx then panic "gpu_ask: FAILED: a refusal brought a channel\n"
  if let _ = again.rx then panic "gpu_ask: FAILED: a refusal brought a channel\n"
  let object = try memcreate (W * H * 4)
  let px = try map object
  let one = try memcreate (ui_gallery.PW * ui_gallery.PH * 4)
  let filled = try map one
  let other = try memcreate (ui_gallery.PW * ui_gallery.PH * 4)
  let painted = try map other
  var drew = OTHER
  began = cpuTicks ()
  if let tx = grant.tx then if let rx = grant.rx then std.wgpu.connect tx rx false { g =>
    drew = draws g px filled painted
  }
  if drew == NOTHING then {
    print "gpu_ask: not checked: the adapter draws nothing\n"
    return
  }
  if drew == UNREAD then panic "gpu_ask: FAILED: the pixels were not read back\n"
  if drew == UNLIKE then panic "gpu_ask: FAILED: the gallery's shader drew other bytes than the gallery's fill makes\n"
  if drew != READ then panic "gpu_ask: FAILED: the grant of a GPU stream brought no channel, or the pixels read back are not the color drawn\n"
  let shot = image.send (clone out) (clone object) px W H
  var n = scene.Node { id = 1, kind = scene.Box, w = f32 W, h = f32 H, paint = scene.ImagePaint, resource = shot.name }
  n.source[2] = f32 W
  n.source[3] = f32 H
  scene.put bytes n ""
  try send out (encode scene.Up { kind = scene.MsgPresent })
  var heard = false
  while !heard {
    let m = try recv inbox
    let k = try scene.kind m
    if k == scene.MsgFrame then heard = true
    if k == scene.MsgRefused then {
      let r = try decode scene.Refused m
      print "gpu_ask: FAILED: the compositor refused " (u32 r.what) " seq " r.seq " for reason " (u32 r.reason) "\n"
      panic "gpu_ask: FAILED: a refusal\n"
    }
  }
  print "gpu_ask: a client of the compositor asked for a GPU stream and was given one, and a second ask was refused for reason " again.reason "; with its own device it cleared " (W * H) " pixels to a color and read them back as that color; a frame showed them as an image, nothing refused\n"
  print "gpu_ask: the gallery's shader drew its images 1 to 4 on that stream to the bytes its own fill makes, " (ui_gallery.PW * ui_gallery.PH * 4) " an image\n"
  print "gpu_ask: the ask was answered in " asked " us and the second in " refused "; the stream's queues, an adapter and a device came in " setup " us; the pixels were drawn and read back in " first " us the first time and " least " at the least of five; the gallery's image of " ui_gallery.PW " by " ui_gallery.PH " was drawn and read back in " shaderfirst " us the first time and " shaderleast " at the least of four, where its fill takes " fillleast "\n"
}

-- A texture of W by H cleared to a color by a render pass of the
-- program's own device on stream g, and read back into into, five
-- times: READ when every pixel came back as that color, opaque, each
-- time, and the gallery's shader then drew each of its images 1 to 4
-- into painted as the gallery's fill made it in filled.
fn draws g ref std.wgpu.Gpu, into view byte, filled view byte, painted view byte -> int = {
  use std.wgpu std.ui.image sys.ui_gallery
  let adapter = try wgpu.requestadapter g
  if adapter.backend == wgpu.BACKEND_NULL then return NOTHING
  let device = try wgpu.adapter.requestdevice g adapter
  let queue = wgpu.device.getqueue g device
  setup = since began
  var d = image.drawn g device queue W H
  var found = READ
  for i in 0..5 {
    let t = cpuTicks ()
    let encoder = wgpu.device.createcommandencoder g device
    var attachments = arr 1 wgpu.RenderPassColorAttachment
    attachments[0] = wgpu.RenderPassColorAttachment { d.view, wgpu.Color { 0.0, 0.2, 1.0, 1.0 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
    let pass = wgpu.command_encoder.beginrenderpass g encoder attachments[0..1]
    wgpu.render_pass.end g pass
    let commands = wgpu.command_encoder.finish g encoder
    wgpu.queue.submit g queue commands
    wgpu.command_buffer.release g commands
    wgpu.render_pass.release g pass
    wgpu.command_encoder.release g encoder
    let came = image.pixels g (ref d) into[0..W * H * 4]
    let us = since t
    if i == 0 then first = us
    if i == 0 || us < least then least = us
    if !came then found = UNREAD
    for p in 0..W * H {
      if found == READ && (into[p * 4] != 0 || into[p * 4 + 1] != 51 || into[p * 4 + 2] != 255 || into[p * 4 + 3] != 255) then found = OTHER
    }
  }
  image.discard g d
  var p = ui_gallery.painteron g device queue
  for n in 1..5 {
    var t = cpuTicks ()
    ui_gallery.fill filled n
    var us = since t
    if n == 1 || us < fillleast then fillleast = us
    t = cpuTicks ()
    if !ui_gallery.paint g (ref p) painted n then found = UNREAD
    us = since t
    if n == 1 then shaderfirst = us
    if n == 1 || us < shaderleast then shaderleast = us
    for i in 0..ui_gallery.PW * ui_gallery.PH * 4 {
      if found == READ && painted[i] != filled[i] then {
        print "gpu_ask: FAILED: byte " i " of the gallery's image " n " is " painted[i] " drawn and " filled[i] " filled\n"
        found = UNLIKE
      }
    }
  }
  found
}
