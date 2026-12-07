-- std.scene.worker: a scene's host in a cell of its own, for the program
-- that spawns it (docs/ui_plan.md 3.1, "A worker of one's own"). The
-- program gives it the GPU, which it then has none of itself (std.wgpu,
-- a Channel has one stream), and is its one client, by the protocol a
-- compositor's client speaks (cell/scene.h): a ring, resources, PRESENT,
-- and FRAME back.
--
--     let down, inbox = channel std.scene.Msg
--     let out, up = channel std.scene.host.Up
--     let gputx, gpurx = endpoint std.wgpu.Note
--     let shows = try memcreate (1280 * 800 * 4)
--     let reads = clone shows
--     let _ = try spawn cell std.scene.worker.serve gputx gpurx down up 1280 800 shows
--
-- It has no window and no Display, which init lends to one cell and that
-- cell cannot pass on: each frame is drawn at a pixel a unit into a
-- picture of w by h, converted as for a memory Display (std.paint.sdr)
-- into shows, w * h * 4 bytes of a Memory object the program made and
-- gave it, keeping a clone to read the frames by, and then the client
-- hears FRAME. A motion is drawn frame after frame with
-- no clock between them. It ends when its client does.

fn serve gputx wchan wgpu.Note, gpurx rchan wgpu.Note, down wchan Msg, up rchan host.Up, w u32, h u32, shows cap Memory = {
  let px = try map shows
  if px.len < int w * int h * 4 then host.fail "a worker's Memory smaller than its frame"
  host.mode = host.Mode { w = w, h = h, period = PERIOD }
  store.period = PERIOD
  let fwdtx, fwd = channel host.Fwd
  var peers = host.PeerCaps { fwdtx = fwdtx }
  var client = host.Boot { kind = u32 sys.BootClient, send = Some down, recv = Some up }
  host.attach peers client
  wgpu.connect gputx gpurx false { g =>
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g w h
    paint.sdr.start g target
    var fonts = paint.emoji.Fonts { }
    var on = true
    while on {
      if !host.dirty then {
        var m = try recv fwd
        host.receive peers m
        if host.live () == 0 then on = false
      }
      if on && host.dirty then {
        let next = store.composited + 1
        store.sync g peers.res fonts (next % 2)
        host.compose next 0 0 false 1 1 1 false
        let f = ref host.snapshots[next % 2]
        store.draw g fonts f.frame paint.Screen { f32 w, f32 h, 1 } target.view
        paint.part g target.view
        if !paint.sdr.show g px[0..int w * int h * 4] then host.fail "the frame was not read back"
        store.composited = next
        host.dirty = store.stillmoving != 0
        host.visible = next % 2
        host.shown peers f host.Shown { u64 next, u64 (monotime ()), PERIOD } 0
      }
    }
  }
}

-- The period a worker's frames are counted by, a 60th of a second: a
-- motion's duration is so many of them (std.scene.store.put).
const PERIOD u64 = 16666667
