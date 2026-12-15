-- tests.gpu_share: a texture that a compositor's client draws with its
-- own GPU device and the compositor shows on a canvas (cell/gpu.h,
-- GPU_SHARE and GPU_PRESENT; cell/scene.h, SCENE_RECORD_NODE_TEXTURE;
-- std.wgpu.shared), from a client beside the compositor.
--
-- A canvas's texture is refused for each reason the scene has: before
-- the client has a stream; for no node, for a box, for a side of 0 and
-- one past 8192, for more pixels than a client's 64 MiB; and, with four
-- canvases showing one each, for a fifth. Then the client draws a
-- shared texture, reads it back as drawn, presents it, and a canvas
-- shows it with nothing refused.
--
-- A picture that comes has the compositor draw a frame, which the
-- client did not ask for. The frame's number says so: from one present
-- of the scene to the next it grows by one on a display at rest, and by
-- two with a picture presented between them. Time passes between the
-- presents, so that the picture has come. The same holds when the
-- record is written again as it was, and when the canvas is deleted
-- and another given the texture in one present: the compositor makes
-- a texture anew each time, while the one before still shows the
-- client's.
--
-- Last, a program shows only what a program it vouched for draws. The
-- client draws a second texture that no canvas shows, and makes eight
-- textures that would show that texture of the stream with the number
-- 1, 2, and so on to 8: they stay zeros, since the gpu cell takes a
-- number as a name the client gave when it vouched, and this client
-- vouched for nobody. Run twice at once, each instance names the other's
-- stream by one of the eight, and the other's texture by the handle its
-- own has, the two being one program:
--   ./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
--     _build/tests/gpu_share.g.bin _build/apps/gpu.g.bin
--   ./run.sh incognito=1 compositor=0 gpu=3 _build/apps/compositor.g.bin \
--     _build/tests/gpu_share.g.bin _build/tests/gpu_share.g.bin _build/apps/gpu.g.bin
-- run: gpu_share: a canvas's texture was refused for reason 4 before the client had a GPU stream; then for reason 1 for no node, 3 for a box, 11 for a side of 0 and for one of 8193, 7 for 128 MiB of pixels and 7 for a fifth canvas, four having one
-- run: gpu_share: with its own device the client drew a shared texture of 64 by 32, read it back as drawn and presented it, and a canvas showed it, nothing refused; the display drew 1 frame from one present of the scene to the next, and 2 with a picture presented between them
-- run: gpu_share: the canvas's record written again as it was, and then the canvas deleted and another given the texture in one present: 2 frames and 2 with a picture presented after each
-- run: gpu_share: eight textures that name the streams 1 to 8 by number show nothing of a texture such a stream draws
const W int = 64

const H int = 32

-- What the painter found: what it was asked for, an adapter that draws
-- nothing, pixels that were not read back, other pixels than it drew,
-- or a picture in a texture that should show none.
const DONE int = 1

const NOTHING int = 2
const UNREAD int = 3
const OTHER int = 4
const SEEN int = 5

-- The painter's answer: what it found, and the texture the canvas is to
-- show.
type Found = rec what int, canvas std.wgpu.shared.Shared

-- What the painter draws with: its device and queue, the texture the
-- canvas shows and its view, the texture nothing shows, the eight that
-- name it by a stream's number, and a buffer a texture is read back
-- through.
type Stage = rec
  device std.wgpu.Device,
  queue std.wgpu.Queue,
  canvas std.wgpu.shared.Shared,
  view std.wgpu.TextureView,
  secret std.wgpu.shared.Shared,
  peeks arr 8 std.wgpu.Texture,
  readback std.wgpu.Buffer

-- The client's two ends of the scene's channel.
type Client = rec out wchan std.scene.Msg, inbox rchan std.scene.Msg

-- The painter as the client holds it: where it is asked and answers.
type Brush = rec asks wchan int, found rchan Found

-- Microseconds since tick t.
fn since t int -> int = (cpuTicks () - t) * 1000000 / cpuHz ()

-- The texture record t written and presented: the compositor refuses
-- it for why, or takes it when that is NoReason. An INFO is answered
-- after the present before it is applied, so the compositor has read
-- the ring by then.
fn expect c ref Client, bytes view byte, t std.scene.CanvasTexture, why std.scene.RefusalReason = {
  use std.scene
  assert scene.trytexture bytes t
  try send c.out (encode scene.Up { kind = scene.MsgPresent })
  try send c.out (encode scene.Up { kind = scene.MsgInfo })
  var refused = 0
  var heard = false
  while !heard {
    let m = try recv c.inbox
    let k = try scene.kind m
    if k == scene.MsgInfo then heard = true
    if k == scene.MsgRefused then {
      let r = try decode scene.Refused m
      if r.what != scene.RefusedRecord || r.seq != scene.seq || r.reason != why then {
        print "gpu_share: FAILED: a texture for node " t.id " of " t.w " by " t.h " was refused for reason " (u32 r.reason) ", not " (u32 why) "\n"
        panic "gpu_share: FAILED: another refusal\n"
      }
      refused = refused + 1
    }
  }
  if refused != (if why == scene.NoReason then 0 else 1) then {
    print "gpu_share: FAILED: a texture for node " t.id " of " t.w " by " t.h " was refused " refused " times, for reason " (u32 why) " or none\n"
    panic "gpu_share: FAILED: a refusal missing, or one too many\n"
  }
  scene.tail = int (load u64 bytes 8)
}

-- us microseconds pass, in which the compositor answers INFOs and
-- draws no frame for them: the frames of presents before have been
-- shown and said by the end.
fn idle c ref Client, us int = {
  let t = cpuTicks ()
  while since t < us {
    try send c.out (encode std.scene.Up { kind = std.scene.MsgInfo })
    var heard = false
    while !heard { heard = try std.scene.kind (try recv c.inbox) == std.scene.MsgInfo }
  }
}

-- The scene presented as it is, and the number of the frame that
-- showed the present.
fn frame c ref Client -> u64 = {
  use std.scene
  try send c.out (encode scene.Up { kind = scene.MsgPresent })
  loop {
    let m = try recv c.inbox
    let k = try scene.kind m
    if k == scene.MsgFrame then return (try decode scene.Frame m).frame
    if k == scene.MsgRefused then panic "gpu_share: FAILED: a refusal of a present that changed nothing\n"
  }
}

-- The frames the display draws from one present of the scene to the
-- next with a picture presented between them.
fn pictured c ref Client, b ref Brush -> u64 = {
  idle c 300000
  let rest = frame c
  try send b.asks 2
  let _ = try recv b.found
  idle c 300000
  frame c - rest
}

-- The test, as said at the top. The four canvases that take the
-- scene's textures name handles the client reserved for nothing: such
-- a canvas shows nothing and is taken, since only the host knows. One
-- of them is deleted then, which gives its place to the canvas that
-- shows the texture.
fn main startup cap Mailbox = {
  use std.scene
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  var c = Client { out, inbox }
  try sendraw c.out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  try send c.out (encode scene.Up { kind = scene.MsgInfo })
  var up = false
  while !up { up = try scene.kind (try recv c.inbox) == scene.MsgInfo }
  scene.put bytes { id = 1, kind = scene.Canvas, w = f32 W, h = f32 H } ""
  scene.put bytes { id = 2, kind = scene.Box, order = 1, x = 80, w = 20, h = 20, color = 0x3C003C003C003C00 } ""
  for i in 3..7 {
    scene.put bytes { id = u32 i, kind = scene.Canvas, order = u32 i, x = f32 (i * 10), y = 40, w = 8, h = 8 } ""
  }
  expect (ref c) bytes scene.CanvasTexture { 1, 1, 0, u32 W, u32 H } scene.BadResource
  var grant = std.ui.image.gpu (clone c.out)
  if grant.reason != 0 then {
    print "gpu_share: FAILED: the ask for a GPU stream was refused for reason " grant.reason "\n"
    panic "gpu_share: FAILED: no GPU stream\n"
  }
  expect (ref c) bytes scene.CanvasTexture { 99, 1, 0, u32 W, u32 H } scene.BadId
  expect (ref c) bytes scene.CanvasTexture { 2, 1, 0, u32 W, u32 H } scene.BadKind
  expect (ref c) bytes scene.CanvasTexture { 1, 1, 0, 0, u32 H } scene.BadNumber
  expect (ref c) bytes scene.CanvasTexture { 1, 1, 0, 8193, u32 H } scene.BadNumber
  expect (ref c) bytes scene.CanvasTexture { 1, 1, 0, 4096, 4096 } scene.BadFull
  for i in 3..7 {
    expect (ref c) bytes scene.CanvasTexture { u32 i, u32 (1000 + i), 0, 8, 8 } scene.NoReason
  }
  expect (ref c) bytes scene.CanvasTexture { 1, 1, 0, u32 W, u32 H } scene.BadFull
  print "gpu_share: a canvas's texture was refused for reason " (u32 scene.BadResource) " before the client had a GPU stream; then for reason " (u32 scene.BadId) " for no node, " (u32 scene.BadKind) " for a box, " (u32 scene.BadNumber) " for a side of 0 and for one of 8193, " (u32 scene.BadFull) " for 128 MiB of pixels and " (u32 scene.BadFull) " for a fifth canvas, four having one\n"
  let asks, todo = channel int 1
  let done, found = channel Found 1
  let _ = spawn coro painter grant todo done
  var b = Brush { asks, found }
  try send b.asks 1
  let first = try recv b.found
  if first.what == NOTHING then {
    print "gpu_share: not checked: the adapter draws nothing\n"
    return
  }
  if first.what == UNREAD then panic "gpu_share: FAILED: the shared texture's pixels were not read back\n"
  if first.what != DONE then panic "gpu_share: FAILED: the shared texture read back is not the color drawn on it\n"
  assert scene.trydelete bytes 6
  let shown = scene.CanvasTexture { 1, first.canvas.texture.id, first.canvas.gen, u32 W, u32 H }
  expect (ref c) bytes shown scene.NoReason
  idle (ref c) 300000
  let before = frame (ref c)
  idle (ref c) 300000
  let rest = frame (ref c)
  let after = rest + pictured (ref c) (ref b)
  if after - rest < 2 then {
    print "gpu_share: FAILED: the display drew " (after - rest) " frames from one present of the scene to the next with a picture presented between them, and " (rest - before) " with none\n"
    panic "gpu_share: FAILED: a picture that came drew no frame\n"
  }
  print "gpu_share: with its own device the client drew a shared texture of " W " by " H ", read it back as drawn and presented it, and a canvas showed it, nothing refused; the display drew " (rest - before) " frame from one present of the scene to the next, and " (after - rest) " with a picture presented between them\n"
  expect (ref c) bytes shown scene.NoReason
  let again = pictured (ref c) (ref b)
  assert scene.trydelete bytes 1
  expect (ref c) bytes scene.CanvasTexture { 3, first.canvas.texture.id, first.canvas.gen, u32 W, u32 H } scene.NoReason
  let moved = pictured (ref c) (ref b)
  if again < 2 || moved < 2 then {
    print "gpu_share: FAILED: with a picture presented, the display drew " again " frames after the canvas's record was written again as it was, and " moved " after the canvas was deleted and another given the texture\n"
    panic "gpu_share: FAILED: a canvas given the texture that a canvas showed before it shows no picture\n"
  }
  print "gpu_share: the canvas's record written again as it was, and then the canvas deleted and another given the texture in one present: " again " frames and " moved " with a picture presented after each\n"
  try send b.asks 3
  if (try recv b.found).what != DONE then panic "gpu_share: FAILED: a texture that names a stream by its number shows what that stream draws\n"
  print "gpu_share: eight textures that name the streams 1 to 8 by number show nothing of a texture such a stream draws\n"
}

-- The client's painter, beside its scene, on the GPU stream in grant:
-- what each ask on todo has it do, and what it found on done. At 1 it
-- makes its device and the textures (stage); at 2 it draws another
-- picture on the canvas's texture and presents it; at 3 it reads the
-- eight textures that name a stream by number.
fn painter grant std.wgpu.Grant, todo rchan int, done wchan Found = {
  use std.wgpu
  let object = try memcreate (W * H * 8)
  let px = try map object
  var g = grant
  if let tx = g.tx then if let rx = g.rx then wgpu.connect tx rx false { gpu =>
    var s = Stage { }
    for ask in todo {
      var what = DONE
      if ask == 1 then {
        if (try wgpu.requestadapter gpu).backend == wgpu.BACKEND_NULL then what = NOTHING else what = stage gpu (ref s) px
      } else if ask == 2 then {
        clear gpu (ref s) s.view 1.0 0.5 0.0
        wgpu.shared.present gpu s.canvas
      } else {
        for k in 0..8 {
          if !read gpu (ref s) s.peeks[k] px then what = UNREAD
          for i in 0..W * H * 8 { if px[i] != 0 then what = SEEN }
        }
      }
      try send done Found { what, s.canvas }
    }
  }
  for _ in todo { try send done Found { what = NOTHING } }
}

-- The painter's device on stream g and what it draws: the canvas's
-- texture cleared to a color, read back as that color and presented;
-- a texture no canvas shows, cleared to another and presented; and the
-- eight that name it as the texture of streams 1 to 8.
-- Half floats, low byte first: 0, 0.25, 1 and an alpha of 1.
fn stage g ref std.wgpu.Gpu, s ref Stage, px view byte -> int = {
  use std.wgpu std.wgpu.shared
  let adapter = try wgpu.requestadapter g
  s.device = try wgpu.adapter.requestdevice g adapter
  s.queue = wgpu.device.getqueue g s.device
  s.readback = wgpu.device.createbuffer g s.device wgpu.BufferDescriptor { u64 (W * H * 8), wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  s.canvas = shared.make g s.device (u32 W) (u32 H)
  s.view = wgpu.texture.createview g s.canvas.texture
  clear g s s.view 0.0 0.25 1.0
  if !read g s s.canvas.texture px then return UNREAD
  for p in 0..W * H {
    let o = p * 8
    if px[o] != 0 || px[o + 1] != 0 || px[o + 2] != 0 || px[o + 3] != 0x34 || px[o + 4] != 0 || px[o + 5] != 0x3C || px[o + 6] != 0 || px[o + 7] != 0x3C then return OTHER
  }
  shared.present g s.canvas
  s.secret = shared.make g s.device (u32 W) (u32 H)
  let secret = wgpu.texture.createview g s.secret.texture
  clear g s secret 1.0 1.0 1.0
  shared.present g s.secret
  for k in 0..8 {
    s.peeks[k] = shared.show g s.device (u32 (k + 1)) s.secret.texture.id s.secret.gen (u32 W) (u32 H)
  }
  DONE
}

-- view cleared to the color red, green, blue, opaque.
fn clear g ref std.wgpu.Gpu, s ref Stage, view std.wgpu.TextureView, red float, green float, blue float = {
  use std.wgpu
  let encoder = wgpu.device.createcommandencoder g s.device
  var attachments = arr 1 wgpu.RenderPassColorAttachment
  attachments[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { red, green, blue, 1.0 }, wgpu.LOAD_CLEAR, wgpu.STORE_STORE }
  let pass = wgpu.command_encoder.beginrenderpass g encoder attachments[0..1]
  wgpu.render_pass.end g pass
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g s.queue commands
  wgpu.command_buffer.release g commands
  wgpu.render_pass.release g pass
  wgpu.command_encoder.release g encoder
}

-- texture's W by H pixels into into, 8 bytes each: false when they did
-- not come.
fn read g ref std.wgpu.Gpu, s ref Stage, texture std.wgpu.Texture, into view byte -> bool = {
  use std.wgpu
  let encoder = wgpu.device.createcommandencoder g s.device
  wgpu.command_encoder.copytexturetobuffer g encoder { texture = texture } wgpu.TexelCopyBufferInfo { s.readback, 0, u32 (W * 8), u32 H } wgpu.Extent3D { u32 W, u32 H, 1 }
  let commands = wgpu.command_encoder.finish g encoder
  wgpu.queue.submit g s.queue commands
  wgpu.command_buffer.release g commands
  wgpu.command_encoder.release g encoder
  let came = wgpu.buffer.mapasync g s.readback wgpu.MAP_READ 0 (u64 (W * H * 8)) into[0..W * H * 8]
  wgpu.buffer.unmap g s.readback
  came
}
