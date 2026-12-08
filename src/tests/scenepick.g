-- The shown frame decides the wheel target and which client may receive keys.
-- An input-enabled sibling covers both scroll groups of the same client.
-- A newer explicit grant also survives a hide of the same generation.
-- The hidden client still participates in frame acknowledgements without an inspector.
-- A put refuses a number that is not finite, a negative size and a field
-- its kind does not name, and a pick at a fractional position hits.
-- A CELL node's radii, each its own, are cut to half its shorter side for
-- the pointer as for the picture; in a corner they cut off the pointer
-- reaches what the home has behind the node, and a node of the home's
-- over the cell is reached before the cell's client. A CELL node is not
-- put over a node that has children, whoever puts it.
fn main = {
  use std.scene std.scene.host std.scene.store sys.desktop
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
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
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadNumber
  bad.x = bits 0x7F800000
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadNumber
  bad.x = 16777218
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadNumber
  bad = box
  bad.w = -1
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadNumber
  bad = box
  bad.source[2] = 8
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 scene.Node { id = 5, kind = scene.Text, radii = scene.round 4 } "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 scene.Node { id = 5, kind = scene.Group, w = 100, h = 100, radii = scene.round 4 } "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  host.compose 1 1 0 0 true 1 1 1 false
  let fractional = ref host.snapshots[1]
  assert (host.pickframe fractional 10.5 20.25 (-1)).node == 5 && (host.pickframe fractional 99.75 99.5 (-1)).node == 5
  assert (host.pickframe fractional 10.25 50 (-1)).slot < 0 && (host.pickframe fractional 99.75 99.75 (-1)).slot < 0
  assert store.delete 0 box.id
  assert store.put 0 group "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 shallow "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 scene.Node { id = 4, kind = scene.Box, order = 2, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  host.compose 1 1 50 50 true 1 1 1 false
  let shown = ref host.snapshots[1]
  assert (host.pickframe shown 50 50 (-1)).node == 4
  let hit = host.pickframe shown 50 50 0
  assert hit.slot == 0 && hit.node == 2 && host.scrollnode hit >= 0
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert host.scrollnode hit >= 0
  deep.scrolly = -45
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert store.nodes[host.scrollnode hit].cur[store.SY] == -45
  assert store.put 0 scene.Node { id = 2, kind = scene.Box, w = 100, h = 100 } "" 0 scene.NoReason == scene.NoReason
  assert host.scrollnode hit < 0
  let held = host.pickframe shown 50 50 (-1)
  var button = scene.Node { id = 4, kind = scene.Box, x = 10, w = 100, h = 100, flags = scene.NODE_INPUT }
  assert store.put 0 button "" 0 scene.NoReason == scene.NoReason
  host.compose 2 2 20 50 true 1 1 1 false
  let placed = host.relocate host.snapshots[0] held
  assert placed.ox == 10 && desktop.samehit held placed
  assert store.delete 0 button.id
  host.compose 4 4 20 50 true 1 1 1 false
  let absent = host.relocate host.snapshots[0] placed
  button.x = 140
  assert store.put 0 button "" 0 scene.NoReason == scene.NoReason
  host.compose 6 6 20 50 true 1 1 1 false
  let release = host.relocate host.snapshots[0] absent
  let replacement = host.pickframe host.snapshots[0] 150 50 (-1)
  assert release.ox == 10 && !desktop.samehit release replacement
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert host.scrollnode hit < 0
  assert host.onscreen shown 0
  host.clients[0].gen = 2
  assert !host.onscreen shown 0 && (host.pickframe shown 50 50 0).slot < 0
  host.clients[0].cell = 11
  store.stamps[0].cell = 11
  host.home = 1
  store.composited = 2
  let pending = ref host.snapshots[0]
  pending.frame.id = 2
  pending.showing[0] = false
  desktop.givekeys 11
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot == 0
  shown.ack[0].gen = 2
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot == 0
  pending.frame.id = 3
  desktop.hiddenroutes shown pending
  assert desktop.focus.slot < 0
  host.home = 0
  host.clients[1] = host.Client { used = true, gen = 3, presented = true, tail = 288 }
  store.stamps[1] = store.Stamp { gen = 3 }
  store.make 1
  assert store.put 1 group "" 0 scene.NoReason == scene.NoReason
  host.compose 4 4 0 0 false 1 1 1 false
  assert pending.frame.rows.len == pending.frame.drawn && pending.ack[1].owes && pending.ack[1].tail == 288
  host.compose 6 6 0 0 false 1 1 1 true
  assert pending.frame.rows.len == pending.frame.drawn + 1 && pending.frame.rows[pending.frame.drawn].tree.region == host.TREE_NO_TILE
  var plain = group
  plain.resource[5] = 77
  assert store.put 1 plain "" 0 scene.NoReason == scene.BadKind
  plain = group
  plain.duration = 40
  assert store.put 1 plain "" 0 scene.NoReason == scene.BadKind
  host.clients[1].cell = 12
  store.stamps[1].cell = 12
  assert store.put 1 scene.Node { id = 2, kind = scene.Box, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 scene.Node { id = 7, kind = scene.Box, order = 8, w = 200, h = 200, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  var mount = scene.Node { id = 8, kind = scene.Cell, order = 9, w = 100, h = 40, cell = 12 }
  mount.radii[0] = 1000
  mount.radii[2] = 10
  mount.radii[3] = 5
  assert store.put 0 mount "" 0 (host.cellcheck 0 mount) == scene.NoReason
  assert store.put 0 scene.Node { id = 9, kind = scene.Box, order = 10, x = 40, w = 20, h = 10, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  store.mounts[1] = store.Mount { 0, 8 }
  host.compose 8 8 0 0 false 1 1 1 false
  let round = ref host.snapshots[0]
  let radii = round.frame.rounds[0].radii
  assert round.frame.roundn == 1 && radii[0] == 20 && radii[1] == 0 && radii[2] == 10 && radii[3] == 5
  let body = host.pickframe round 50 20 (-1)
  let square = host.pickframe round 99 1 (-1)
  assert body.slot == 1 && body.node == 2 && square.slot == 1 && square.node == 2
  let topleft = host.pickframe round 2 2 (-1)
  let low = host.pickframe round 99 39 (-1)
  let lowleft = host.pickframe round 1 39 (-1)
  assert topleft.slot == 0 && topleft.node == 7 && low.slot == 0 && low.node == 7 && lowleft.slot == 0 && lowleft.node == 7
  let over = host.pickframe round 50 5 (-1)
  let beside = host.pickframe round 150 150 (-1)
  assert over.slot == 0 && over.node == 9 && beside.slot == 0 && beside.node == 7
  assert store.put 0 scene.Node { id = 1, kind = scene.Cell, w = 10, h = 10, cell = 13 } "" 0 scene.NoReason == scene.BadParent
  heldkey ()
  print "scenepick: sibling wheel and pointer hits, node replacement, slot reuse, focus across a pending hide, number and kind refusals, fractional picks, a rounded cell's corners and a held key's field passed\n"
}

-- A key held in a field is that field's (sys.desktop.fieldkey): its
-- repeat types while the field has the keys, and types nothing once
-- the field is gone, into a field made after it that has the old one's
-- place and the keys. The key is a field's again at its next press.
fn heldkey = {
  use std.scene.field std.scene std.scene.store sys.desktop
  let n = scene.Node { id = 20, kind = scene.Field, order = 20, w = 100, h = 24, em = 14, weight = u32 (std.text.variation.coord 500 + std.text.variation.ONE), line = 16, padx = 4, pady = 4 }
  assert store.put 0 n "" 0 scene.NoReason == scene.NoReason
  let e = field.of 0 20
  desktop.focus.slot = 0
  field.chosen[0] = e + 1
  let down = sys.InputRecord { kind = sys.Key, code = 30, value = 1 }
  var again = down
  again.value = 2
  var up = down
  up.value = 0
  assert desktop.fieldkey down && desktop.fieldkey again && field.fields[e].len == 2
  assert store.delete 0 20
  var m = n
  m.id = 21
  assert store.put 0 m "" 0 scene.NoReason == scene.NoReason
  let f = field.of 0 21
  field.chosen[0] = f + 1
  assert f == e && desktop.fieldkey again && field.fields[f].len == 0
  assert desktop.fieldkey up && !desktop.fieldkey up
  assert desktop.fieldkey down && desktop.fieldkey again && desktop.fieldkey up && field.fields[f].len == 2
  assert store.delete 0 21
  desktop.focus.slot = -1
}

-- The f32 whose binary32 bits are v: a NaN or an infinity, which no
-- literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scenepick: FAILED: no f32 of bits\n"
