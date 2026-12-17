-- std.scene.worker: a scene's host in a cell of its own, for the program
-- that spawns it (docs/scene.md 3.1, "A worker of one's own"). The
-- program gives it the GPU, which it then has none of itself (std.wgpu,
-- a Channel has one stream), and is its one client, by the protocol a
-- compositor's client speaks (cell/scene.h): a ring, resources, PRESENT,
-- and FRAME back.
--
-- Pass the GPU Mailbox startup intact. The worker opens both directions.
--
--     let down, inbox = channel std.scene.Msg 16
--     let out, up = channel std.scene.host.Up
--     let shows = try memcreate (1280 * 800 * 4)
--     let reads = clone shows
--     let _ = try spawn cell std.scene.worker.serve startup down up 1280 800 shows
--
-- It has no window and no Display, which init lends to one cell and that
-- cell cannot pass on: each frame is drawn at a pixel a unit into a
-- picture of w by h, converted as for a memory Display (std.paint.sdr)
-- into shows, w * h * 4 bytes of a Memory object the program made and
-- gave it, keeping a clone to read the frames by, and then the client
-- hears FRAME. w is a multiple of 64, since a row read back is a
-- multiple of 256 bytes, and neither side is past SIDE.
--
-- down has room for the messages the program has not read yet, as the
-- 16 above. The worker never waits for its client: a message that finds
-- no room is lost with a line, as a compositor's is, and with no room
-- at all, which a channel made without a number has, every message the
-- program is not waiting for at that moment is lost.
--
-- It has no display's tick either, so it draws a frame when its client
-- presents, or asks for one (NEXT), and at no other time: a motion is
-- then where the time since it was put has it, by this cell's clock in
-- sixtieths of a second. An error of the GPU's device ends it with a line, as it ends
-- a compositor. It ends with the program, or when the program drops the
-- cell it spawned. Its host's own lines say "compositor:", and name its
-- client cell 0: a worker is not told its program's number.

fn serve gpu cap Mailbox, down wchan Msg, up rchan host.Up, w u32, h u32, shows cap Memory = {
  let tx, rx = mailbox.split wgpu.Note gpu
  serveon tx rx down up w h shows
}

-- A stream minted by a G peer arrives as two typed directions.
fn serveon tx wchan wgpu.Note, rx rchan wgpu.Note, down wchan Msg, up rchan host.Up, w u32, h u32, shows cap Memory = {
  if w == 0 || h == 0 || w % 64 != 0 || w > SIDE || h > SIDE then fail "a frame that has no size, whose width is not a multiple of 64, or that is past 4096 a side"
  let px = try map shows
  if px.len < int w * int h * 4 then fail "a Memory smaller than its frame"
  host.mode = host.Mode { w = w, h = h, period = PERIOD }
  store.setperiod PERIOD
  let fwdtx, fwd = channel host.Fwd
  var peers = host.PeerCaps { fwdtx = fwdtx }
  var client = host.Boot { kind = u32 sys.BootClient, send = Some down, recv = Some up }
  host.attach peers client
  wgpu.runon tx rx { g =>
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g w h
    let ink = paint.target g target.w target.h
    paint.sdr.start g target
    var fonts = paint.emoji.Fonts { }
    loop {
      var m = try recv fwd
      host.receive peers m
      host.tellends peers
      if host.dirty then {
        let next = store.composited + 1
        store.sync g peers.res fonts (next % 2)
        host.compose next (u64 (monotime ()) / PERIOD) 0 0 false 1 1 1 false
        let f = ref host.snapshots[next % 2]
        store.draw g fonts f.frame paint.Screen { f32 w, f32 h, 1 } ink.view
        paint.part g ink.view
        paint.present g ink target.view
        if !paint.sdr.show g px[0..int w * int h * 4] then fail "the frame was not read back"
        said g
        store.composited = next
        host.dirty = false
        host.visible = next % 2
        host.shown peers f host.Shown { u64 next, u64 (monotime ()), PERIOD } 0
      }
    }
  }
}

-- The most a worker's frame is across, each way: at 4096 its picture's
-- read back buffer, eight bytes a pixel, is half of what a device gives
-- one buffer.
const SIDE u32 = 4096

fn fail what str = {
  print "worker: FAILED: " what "\n"
  exit 1
}

-- What the device said: nothing, or the worker ends, since it sends the
-- GPU nothing its client chose but numbers the scene has checked.
fn said g ref wgpu.Gpu = select {
  recv g.events message => {
    let e = try message
    print "worker: FAILED: the GPU's device: "
    wgpu.say e
    exit 1
  }
  default => { }
}

-- The period a worker's time is counted by, a 60th of a second: the
-- tick of a frame it draws is its clock's count of them.
const PERIOD u64 = 16666667
