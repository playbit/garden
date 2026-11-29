-- The shown frame decides the wheel target and which client may receive keys.
-- An input-enabled sibling covers both scroll groups of the same client.
-- A newer explicit grant also survives a hide of the same generation.
-- The hidden client still participates in frame acknowledgements without an inspector.
fn main = {
  use std.scene.host std.scene sys.desktop
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  host.clients[0] = host.Client { used = true, gen = 1 }
  for i in 0..host.NODES { push host.nodes host.Node { n = scene.Node { kind = scene.Group } } }
  let group = scene.Node { id = 1, kind = scene.Group, w = 100, h = 100 }
  var deep = group
  deep.id = 2
  deep.parent = 1
  deep.flags = scene.NODE_SCROLL
  deep.srch = 300
  var shallow = deep
  shallow.id = 3
  shallow.parent = 0
  shallow.order = 1
  assert host.put 0 group "" 0 == scene.NoReason
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.put 0 shallow "" 0 == scene.NoReason
  assert host.put 0 scene.Node { id = 4, kind = scene.Rect, order = 2, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 == scene.NoReason
  host.compose 1 50 50 true 2 false
  let shown = ref host.snapshots[1]
  assert (host.pickframe shown 50 50 (-1)).node == 4
  let hit = host.pickframe shown 50 50 0
  assert hit.slot == 0 && hit.node == 2 && host.scrollnode hit >= 0
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.scrollnode hit >= 0
  deep.scrolly = -45
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.nodes[host.scrollnode hit].cursy == -45
  assert host.put 0 scene.Node { id = 2, kind = scene.Rect, w = 100, h = 100 } "" 0 == scene.NoReason
  assert host.scrollnode hit < 0
  let held = host.pickframe shown 50 50 (-1)
  var button = scene.Node { id = 4, kind = scene.Rect, x = 10, w = 100, h = 100, flags = scene.NODE_INPUT }
  assert host.put 0 button "" 0 == scene.NoReason
  host.compose 2 20 50 true 2 false
  let placed = host.relocate host.snapshots[0] held
  assert placed.ox == 10 && desktop.samehit held placed
  assert host.delete 0 button.id
  host.compose 4 20 50 true 2 false
  let absent = host.relocate host.snapshots[0] placed
  button.x = 140
  assert host.put 0 button "" 0 == scene.NoReason
  host.compose 6 20 50 true 2 false
  let release = host.relocate host.snapshots[0] absent
  let replacement = host.pickframe host.snapshots[0] 150 50 (-1)
  assert release.ox == 10 && !desktop.samehit release replacement
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.scrollnode hit < 0
  assert host.onscreen shown 0
  host.clients[0].gen = 2
  assert !host.onscreen shown 0 && (host.pickframe shown 50 50 0).slot < 0
  host.clients[0].cell = 11
  host.home = 1
  host.composited = 2
  let pending = ref host.snapshots[0]
  pending.id = 2
  pending.showing[0] = false
  desktop.givekeys 11
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot == 0
  shown.ack[0].gen = 2
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot == 0
  pending.id = 3
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot < 0
  host.home = 0
  host.clients[1] = host.Client { used = true, gen = 3, presented = true, tail = 288 }
  for i in 0..host.NODES { push host.nodes host.Node { n = group } }
  assert host.put 1 group "" 0 == scene.NoReason
  host.compose 4 0 0 false 2 false
  assert pending.rows.len == pending.drawn && pending.ack[1].owes && pending.ack[1].tail == 288
  host.compose 6 0 0 false 2 true
  assert pending.rows.len == pending.drawn + 1 && pending.rows[pending.drawn].tree.tile == host.TREE_NO_TILE
  print "scenepick: sibling wheel and pointer hits, node replacement, slot reuse and focus across a pending hide passed\n"
}
