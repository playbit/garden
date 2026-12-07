-- The shown frame decides the wheel target and which client may receive keys.
-- An input-enabled sibling covers both scroll groups of the same client.
-- A newer explicit grant also survives a hide of the same generation.
-- The hidden client still participates in frame acknowledgements without an inspector.
-- A put refuses a number that is not finite, a negative size and a field
-- its kind does not name, and a pick at a fractional position hits.
fn main = {
  use std.scene.host std.scene sys.desktop
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  host.clients[0] = host.Client { used = true, gen = 1 }
  for _ in 0..host.NODES { push host.nodes host.Node { n = scene.Node { kind = scene.Group } } }
  let group = scene.Node { id = 1, kind = scene.Group, w = 100, h = 100 }
  var deep = group
  deep.id = 2
  deep.parent = 1
  deep.flags = scene.NODE_SCROLL
  deep.contenth = 300
  var shallow = deep
  shallow.id = 3
  shallow.parent = 0
  shallow.order = 1
  let box = scene.Node { id = 5, kind = scene.Box, x = 10.5, y = 20.25, w = 89.5, h = 79.5, flags = scene.NODE_INPUT }
  var bad = box
  bad.x = bits 0x7FC00000
  assert host.put 0 bad "" 0 == scene.BadNumber
  bad.x = bits 0x7F800000
  assert host.put 0 bad "" 0 == scene.BadNumber
  bad.x = 16777218
  assert host.put 0 bad "" 0 == scene.BadNumber
  bad = box
  bad.w = -1
  assert host.put 0 bad "" 0 == scene.BadNumber
  bad = box
  bad.source[2] = 8
  assert host.put 0 bad "" 0 == scene.BadKind
  assert host.put 0 scene.Node { id = 5, kind = scene.Text, radii = scene.round 4 } "" 0 == scene.BadKind
  assert host.put 0 scene.Node { id = 5, kind = scene.Group, w = 100, h = 100, radii = scene.round 4 } "" 0 == scene.BadKind
  assert host.put 0 box "" 0 == scene.NoReason
  host.compose 1 0 0 true 1 1 1 false
  let fractional = ref host.snapshots[1]
  assert (host.pickframe fractional 10.5 20.25 (-1)).node == 5 && (host.pickframe fractional 99.75 99.5 (-1)).node == 5
  assert (host.pickframe fractional 10.25 50 (-1)).slot < 0 && (host.pickframe fractional 99.75 99.75 (-1)).slot < 0
  assert host.delete 0 box.id
  assert host.put 0 group "" 0 == scene.NoReason
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.put 0 shallow "" 0 == scene.NoReason
  assert host.put 0 scene.Node { id = 4, kind = scene.Box, order = 2, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 == scene.NoReason
  host.compose 1 50 50 true 1 1 1 false
  let shown = ref host.snapshots[1]
  assert (host.pickframe shown 50 50 (-1)).node == 4
  let hit = host.pickframe shown 50 50 0
  assert hit.slot == 0 && hit.node == 2 && host.scrollnode hit >= 0
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.scrollnode hit >= 0
  deep.scrolly = -45
  assert host.put 0 deep "" 0 == scene.NoReason
  assert host.nodes[host.scrollnode hit].cursy == -45
  assert host.put 0 scene.Node { id = 2, kind = scene.Box, w = 100, h = 100 } "" 0 == scene.NoReason
  assert host.scrollnode hit < 0
  let held = host.pickframe shown 50 50 (-1)
  var button = scene.Node { id = 4, kind = scene.Box, x = 10, w = 100, h = 100, flags = scene.NODE_INPUT }
  assert host.put 0 button "" 0 == scene.NoReason
  host.compose 2 20 50 true 1 1 1 false
  let placed = host.relocate host.snapshots[0] held
  assert placed.ox == 10 && desktop.samehit held placed
  assert host.delete 0 button.id
  host.compose 4 20 50 true 1 1 1 false
  let absent = host.relocate host.snapshots[0] placed
  button.x = 140
  assert host.put 0 button "" 0 == scene.NoReason
  host.compose 6 20 50 true 1 1 1 false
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
  for _ in 0..host.NODES { push host.nodes host.Node { n = group } }
  assert host.put 1 group "" 0 == scene.NoReason
  host.compose 4 0 0 false 1 1 1 false
  assert pending.rows.len == pending.drawn && pending.ack[1].owes && pending.ack[1].tail == 288
  host.compose 6 0 0 false 1 1 1 true
  assert pending.rows.len == pending.drawn + 1 && pending.rows[pending.drawn].tree.tile == host.TREE_NO_TILE
  print "scenepick: sibling wheel and pointer hits, node replacement, slot reuse, focus across a pending hide, number and kind refusals and fractional picks passed\n"
}

-- The f32 whose binary32 bits are v: a NaN or an infinity, which no
-- literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scenepick: FAILED: no f32 of bits\n"
