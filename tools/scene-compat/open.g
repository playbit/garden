-- One visible client, one rejected and one admitted. No pending
-- connection may be a tile or change the first client's size.
-- An original size-only caller sends INFO with no preceding RING.
-- Another client supplies a ring but never requests INFO.
fn main = {
  use std.scene std.scene.host std.scene.store
  host.mode = host.Mode { w = 1280, h = 800, period = 16666667 }
  let forward, forwarded = channel host.Fwd 16
  var caps = host.PeerCaps { fwdtx = forward }
  store.make 0
  host.seen = 1
  let replies, previous = channel scene.Msg 16
  caps.txs[0] = Some replies
  host.clients[0] = host.Client { used = true, hasring = true, cell = 1, gen = 1 }
  host.clients[0].told = host.info 0
  assert store.put 0 { id = 1, kind = scene.Box, w = 10, h = 10, color = 0x3C00000000003C00 } "" 0 scene.NoReason == scene.NoReason
  let old = store.nodes[0].lifetime
  for k in 1..3 {
    let tx, inbox = channel scene.Msg 16
    let out, rx = channel host.Up 16
    var m = host.Boot { kind = u32 sys.BootClient, cell = 1 + u32 k, send = Some tx, recv = Some rx }
    host.attach caps m
    let ring = try memcreate scene.RING_SIZE
    let bytes = try map ring
    store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
    try send out host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
    var opened = try recv forwarded
    host.receive caps opened
    assert (host.info 0).w == 1280 && !host.tiled k
    try send out host.Up { kind = u32 scene.MsgInfo, cell = (if k == 1 then 2 else 1) }
    var ask = try recv forwarded
    host.receive caps ask
    let reply = try recv inbox
    if k == 1 then {
      assert try scene.kind reply == scene.MsgRefused
      scene.put bytes { id = 1, kind = scene.Box, w = 10, h = 10 } ""
      try send out host.Up { kind = u32 scene.MsgPresent }
      var queued = try recv forwarded
      host.receive caps queued
      assert host.clients[k].dropped
      assert host.clients[k].tail == 0 && !host.tiled k && (host.info 0).w == 1280
      assert store.nodeof k 1 == -1 && store.resourcecount == 0
      continue
    }
    let size = try decode scene.Info reply
    let neighbor = try decode scene.Info (try recv previous)
    assert size.kind == scene.MsgSupported && size.w == 640
    assert neighbor.kind == scene.MsgInfo && neighbor.w == 640
    assert store.nodes[0].lifetime == old
    host.mode.w = 1000
    host.retile caps
    let resized = try decode scene.Info (try recv inbox)
    assert resized.kind == scene.MsgInfo && resized.w == 500
    scene.put bytes { id = 1, kind = scene.Box, flags = scene.NODE_INPUT, w = 50, h = 50, color = 0x3C00000000003C00 } ""
    try send out host.Up { kind = u32 scene.MsgPresent }
    var present = try recv forwarded
    host.receive caps present
    host.compose 1 1 0 0 false 1 1 1 true
    assert (host.pickframe host.snapshots[1] 510 10 (-1)).slot == k
  }
  for k in 3..5 {
    let tx, inbox = channel scene.Msg 16
    let out, rx = channel host.Up 16
    var m = host.Boot { kind = u32 sys.BootClient, cell = 1 + u32 k, send = Some tx, recv = Some rx }
    host.attach caps m
    assert !host.tiled k && host.tiles () == k - 1
    if k == 3 then {
      try send out host.Up { kind = u32 scene.MsgInfo }
      var ask = try recv forwarded
      host.receive caps ask
      let size = try decode scene.Info (try recv inbox)
      assert size.kind == scene.MsgInfo && size.w == 333 && !host.clients[k].hasring
    } else {
      let ring = try memcreate scene.RING_SIZE
      let bytes = try map ring
      store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
      try send out host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
      var opened = try recv forwarded
      host.receive caps opened
      assert !host.tiled k && (host.info 0).w == 333
      scene.put bytes { id = 1, kind = scene.Box, flags = scene.NODE_INPUT, w = 50, h = 50, color = 0x3C00000000003C00 } ""
      try send out host.Up { kind = u32 scene.MsgPresent }
      var present = try recv forwarded
      host.receive caps present
      host.compose 2 2 0 0 false 1 1 1 true
      let shown = ref host.snapshots[0]
      assert (host.pickframe shown 760 10 (-1)).slot == k
      host.shown caps shown host.Shown { 2, 2, 16666667 } 0
      let frame = try decode scene.Frame (try recv inbox)
      assert frame.kind == scene.MsgFrame && frame.tail == load u64 bytes 8
    }
    assert host.tiled k && host.tiles () == k && host.live () == k + 1
  }
  for i in 0..3 {
    let width = if i == 0 then 500 else if i == 1 then 333 else 250
    let size = try decode scene.Info (try recv previous)
    assert size.kind == scene.MsgInfo && size.w == u32 width
  }
  print "open: refusal, resize order, size only, skip INFO and input passed\n"
}
