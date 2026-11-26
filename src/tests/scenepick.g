-- The shown frame decides the wheel target and which client may receive keys.
-- An input-enabled sibling covers both scroll groups of the same client.
-- A newer explicit grant also survives a hide of the same generation.
-- The hidden client still participates in frame acknowledgements without an inspector.
fn main = {
  std.scene.host.mode = std.scene.host.Mode { w = 200, h = 200, period = 16000000 }
  std.scene.host.clients[0] = std.scene.host.Client { used = true, gen = 1 }
  for i in 0..std.scene.host.NODES {
    push std.scene.host.nodes std.scene.host.Node { n = std.scene.Node { kind = std.scene.Group } }
  }
  let group = std.scene.Node { id = 1, kind = std.scene.Group, w = 100, h = 100 }
  var deep = group
  deep.id = 2
  deep.parent = 1
  deep.flags = std.scene.NODE_SCROLL
  deep.srch = 300
  var shallow = deep
  shallow.id = 3
  shallow.parent = 0
  shallow.order = 1
  assert std.scene.host.put 0 group "" 0 == std.scene.NoReason
  assert std.scene.host.put 0 deep "" 0 == std.scene.NoReason
  assert std.scene.host.put 0 shallow "" 0 == std.scene.NoReason
  assert std.scene.host.put 0 std.scene.Node { id = 4, kind = std.scene.Rect, order = 2, w = 100, h = 100, flags = std.scene.NODE_INPUT } "" 0 == std.scene.NoReason
  std.scene.host.compose 1 50 50 true 2 false
  let shown = ref std.scene.host.snapshots[1]
  assert (std.scene.host.pickframe shown 50 50 (-1)).node == 4
  let hit = std.scene.host.pickframe shown 50 50 0
  assert hit.slot == 0 && hit.node == 2 && std.scene.host.scrollnode hit >= 0
  assert std.scene.host.put 0 deep "" 0 == std.scene.NoReason
  assert std.scene.host.scrollnode hit >= 0
  deep.scrolly = -45
  assert std.scene.host.put 0 deep "" 0 == std.scene.NoReason
  assert std.scene.host.nodes[std.scene.host.scrollnode hit].cursy == -45
  assert std.scene.host.put 0 std.scene.Node { id = 2, kind = std.scene.Rect, w = 100, h = 100 } "" 0 == std.scene.NoReason
  assert std.scene.host.scrollnode hit < 0
  let held = std.scene.host.pickframe shown 50 50 (-1)
  var button = std.scene.Node { id = 4, kind = std.scene.Rect, x = 10, w = 100, h = 100, flags = std.scene.NODE_INPUT }
  assert std.scene.host.put 0 button "" 0 == std.scene.NoReason
  std.scene.host.compose 2 20 50 true 2 false
  let placed = std.scene.host.relocate std.scene.host.snapshots[0] held
  assert placed.ox == 10 && sys.desktop.samehit held placed
  assert std.scene.host.delete 0 button.id
  std.scene.host.compose 4 20 50 true 2 false
  let absent = std.scene.host.relocate std.scene.host.snapshots[0] placed
  button.x = 140
  assert std.scene.host.put 0 button "" 0 == std.scene.NoReason
  std.scene.host.compose 6 20 50 true 2 false
  let release = std.scene.host.relocate std.scene.host.snapshots[0] absent
  let replacement = std.scene.host.pickframe std.scene.host.snapshots[0] 150 50 (-1)
  assert release.ox == 10 && !sys.desktop.samehit release replacement
  assert std.scene.host.put 0 deep "" 0 == std.scene.NoReason
  assert std.scene.host.scrollnode hit < 0
  assert std.scene.host.onscreen shown 0
  std.scene.host.clients[0].gen = 2
  assert !std.scene.host.onscreen shown 0 && (std.scene.host.pickframe shown 50 50 0).slot < 0
  std.scene.host.clients[0].cell = 11
  std.scene.host.home = 1
  std.scene.host.composited = 2
  let pending = ref std.scene.host.snapshots[0]
  pending.id = 2
  pending.showing[0] = false
  sys.desktop.givekeys 11
  sys.desktop.hiddenroutes shown pending
  assert sys.desktop.focus.slot == 0
  shown.ack[0].gen = 2
  sys.desktop.hiddenroutes shown pending
  assert sys.desktop.focus.slot == 0
  pending.id = 3
  sys.desktop.hiddenroutes shown pending
  assert sys.desktop.focus.slot < 0
  std.scene.host.home = 0
  std.scene.host.clients[1] = std.scene.host.Client { used = true, gen = 3, presented = true, tail = 288 }
  for i in 0..std.scene.host.NODES { push std.scene.host.nodes std.scene.host.Node { n = group } }
  assert std.scene.host.put 1 group "" 0 == std.scene.NoReason
  std.scene.host.compose 4 0 0 false 2 false
  assert pending.rows.len == pending.drawn && pending.ack[1].owes && pending.ack[1].tail == 288
  std.scene.host.compose 6 0 0 false 2 true
  assert pending.rows.len == pending.drawn + 1 && pending.rows[pending.drawn].tree.tile == std.scene.host.TREE_NO_TILE
  print "scenepick: sibling wheel and pointer hits, node replacement, slot reuse and focus across a pending hide passed\n"
}
