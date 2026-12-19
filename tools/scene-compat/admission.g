-- A fresh connection, beside a client with a live tree. Queue a valid
-- put and present even after refusal, as a writer without INFO can do.
fn main = {
  use std.scene std.scene.host std.scene.store
  host.mode = host.Mode { w = 1280, h = 800, period = 16666667 }
  let forward, forwarded = channel host.Fwd 16
  var caps = host.PeerCaps { fwdtx = forward }
  store.make 0
  host.seen = 1
  host.clients[0] = host.Client { used = true, hasring = true, cell = 1, gen = 1 }
  assert store.put 0 { id = 1, kind = scene.Box, w = 10, h = 10, color = 0x3C00000000003C00 } "" 0 scene.NoReason == scene.NoReason
  let old = store.nodes[0].lifetime
  let before = host.info 0
  let resources = store.resourcecount
  for k in 1..4 {
    let tx, inbox = channel scene.Msg 16
    let out, rx = channel host.Up 16
    var m = host.Boot { kind = u32 sys.BootClient, cell = 1 + u32 k, send = Some tx, recv = Some rx }
    host.attach caps m
    assert (host.info 0).w == before.w && !host.tiled k
    let ring = try memcreate scene.RING_SIZE
    let bytes = try map ring
    store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
    scene.put bytes { id = 1, kind = scene.Box, w = 10, h = 10 } ""
    if k == 3 then {
      try send out host.Up { kind = u32 scene.MsgResource }
    } else {
      try send out host.Up { kind = u32 scene.MsgRing, cell = (if k == 1 then 0 else 99), object = Some (clone ring) }
    }
    try send out host.Up { kind = u32 scene.MsgRing, cell = scene.WIRE, object = Some (clone ring) }
    try send out host.Up { kind = u32 scene.MsgPresent }
    for _ in 0..3 {
      var f = try recv forwarded
      host.receive caps f
    }
    let refusal = try decode scene.Refused (try recv inbox)
    assert refusal.kind == scene.MsgRefused && refusal.what == scene.RefusedRing
    assert host.clients[k].dropped && !host.clients[k].hasring && host.clients[k].tail == 0
    assert store.nodeof k 1 == -1 && store.resourcecount == resources && host.clients[k].held == 0
    assert store.nodeof 0 1 == 0 && store.nodes[0].lifetime == old && (host.info 0).w == before.w
  }
  print "admission: no tile, node, resource or tail change on refusal\n"
}
