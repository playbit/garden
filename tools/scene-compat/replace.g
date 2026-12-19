-- A display owner staging a second view of the same document. No INFO
-- exchange in this test. The session supplies the final publication tail
-- after a successful description and keeps the candidate still.
type Target = rec
  slot int,
  gen int,
  cell u32,
  mount u32,
  lifetime u64,
  tail u64
-- Only called on the snapshot that the display owner just made visible.
-- The toy view is one input box. Require a nonempty clip in the intended
-- CELL, within the drawn prefix, and its actual input target.
fn displayed t Target -> bool = {
  use std.scene.host
  let s = ref host.snapshots[host.visible]
  if !host.onscreen s t.slot || s.ack[t.slot].gen != t.gen || s.ack[t.slot].tail != t.tail then return false
  for i in 0..s.frame.drawn {
    let r = ref s.frame.rows[i]
    if r.slot != 0 || !r.embed || r.tree.node.id != t.mount || r.lifetime != t.lifetime || r.tree.node.cell != t.cell then continue
    if i + 1 >= s.frame.drawn then return false
    let v = ref s.frame.rows[i + 1]
    return v.slot == t.slot && v.tree.cell == t.cell && v.tree.visw > 0 && v.tree.vish > 0 && (host.pick 10 10 (-1)).slot == t.slot
  }
  false
}
fn mount c ref std.scene.host.PeerCaps, cell u32, x f32 = {
  use std.scene std.scene.store std.scene.host
  let n = scene.Node { id = 1, kind = scene.Cell, cell = cell, x = x, w = 100, h = 100 }
  assert store.put 0 n "" 0 (host.cellcheck 0 n) == scene.NoReason
  host.embeds c
}
-- Simulate sys.desktop.onframe with one picture in flight. The display
-- tick is a different counter from the composition id.
fn show c ref std.scene.host.PeerCaps, id int = {
  use std.scene.host
  host.visible = id % 2
  assert host.snapshots[host.visible].frame.id == id
  host.shown c host.snapshots[host.visible] host.Shown { u64 (700 + id), u64 id, 16666667 } 0
}
-- Negative control. Even a mounted, hittable first flush is partial.
-- A mount outside the display sets showing but contributes no visible box.
fn main = {
  use std.scene std.scene.host std.scene.store
  host.mode = host.Mode { w = 1280, h = 800, period = 16666667 }
  host.home = 0
  store.make 2
  let forward, _ = channel host.Fwd 16
  var caps = host.PeerCaps { fwdtx = forward }
  let tx, inbox = channel scene.Msg 16
  caps.txs[2] = Some tx
  for k in 0..3 {
    host.clients[k] = host.Client { used = true, cell = u32 (1 + k), gen = 1 }
    store.stamps[k] = store.Stamp { cell = u32 (1 + k), gen = 1 }
  }
  var box = scene.Node { id = 1, kind = scene.Box, w = 40, h = 40, flags = scene.NODE_INPUT, color = 0x3C00000000003C00 }
  assert store.put 1 box "" 0 scene.NoReason == scene.NoReason
  mount caps 2 0
  host.compose 1 1 0 0 false 1 1 1 true
  show caps 1
  assert (host.pick 10 10 (-1)).slot == 1
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  host.clients[2].hasring = true
  let other = clone ring
  let peer = try map other
  caps.rings[2] = Some std.paint.Mapped { mem = other, bytes = peer }
  var present = host.Fwd { slot = 2, gen = 1, m = host.Up { kind = u32 scene.MsgPresent } }
  var count = 0
  while scene.tryput bytes box "" { count = count + 1 }
  assert count == 5040
  host.receive caps present
  host.compose 2 2 0 0 false 1 1 1 true
  show caps 2
  let first = try decode scene.Frame (try recv inbox)
  assert first.kind == scene.MsgFrame && first.tail == load u64 bytes 8
  assert !host.onscreen host.snapshots[0] 2 && (host.pick 10 10 (-1)).slot == 1
  scene.tail = int first.tail
  box.color = 0x3C003C0000000000
  scene.put bytes box ""
  let goal = Target { 2, 1, 3, 1, store.nodes[0].lifetime, load u64 bytes 8 }
  assert goal.tail > first.tail
  mount caps 3 0
  host.compose 3 3 0 0 false 1 1 1 true
  show caps 3
  assert (host.pick 10 10 (-1)).slot == 2 && !displayed goal
  mount caps 2 0
  host.receive caps present
  host.compose 4 4 0 0 false 1 1 1 true
  show caps 4
  let last = try decode scene.Frame (try recv inbox)
  assert last.kind == scene.MsgFrame && last.tail == goal.tail && !displayed goal
  assert (host.pick 10 10 (-1)).slot == 1
  mount caps 3 1400
  host.compose 5 5 0 0 false 1 1 1 true
  show caps 5
  assert host.onscreen host.snapshots[1] 2 && !displayed goal
  mount caps 2 0
  host.compose 6 6 0 0 false 1 1 1 true
  show caps 6
  mount caps 3 0
  host.compose 7 7 0 0 false 1 1 1 true
  assert !displayed goal && (host.pick 10 10 (-1)).slot == 1
  show caps 7
  assert displayed goal && !host.snapshots[1].ack[2].owes
  var wrong = goal
  wrong.lifetime = wrong.lifetime + 1
  assert !displayed wrong
  assert store.nodeof 1 1 >= 0
  host.clients[2].gen = 2
  assert !displayed goal
  print "replace: partial " first.tail " final " last.tail " hidden, clipped, wrong mount, pending and stale excluded\n"
}
