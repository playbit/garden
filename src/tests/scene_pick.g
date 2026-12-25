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
-- The inspector's record sizes match the desktop and gateway strides.
-- At the bottom right, nine units from the right side, the smooth
-- shoulder cuts off more than 0.1 units. A circular arc would cut 0.05.
-- The top left shoulder extends past the midpoint of the left edge.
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
  bad.flags = scene.NODE_PIXEL_SHADOW
  bad.source[2] = -1
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadKind
  bad.source[2] = 1
  bad.source[0] = 0.5
  assert store.put 0 bad "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 { id = 5, kind = scene.GlyphRun, radii = scene.round 4 } "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 { id = 5, kind = scene.Group, w = 100, radii = scene.round 4 } "" 0 scene.NoReason == scene.BadKind
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  host.compose 1 1 0 0 true 1 1 1 false
  let fractional = ref host.snapshots[1]
  assert (host.pickframe fractional 10.5 20.25 (-1)).node == 5 && (host.pickframe fractional 99.75 99.5 (-1)).node == 5
  assert (host.pickframe fractional 10.25 50 (-1)).slot < 0 && (host.pickframe fractional 99.75 99.75 (-1)).slot < 0
  desktop.displayw = 200
  desktop.displayh = 200
  var caret = scene.Caret { node = box.id, generation = 7, field = scene.TextInput, x = 89, y = 2.75, w = 1, h = 16 }
  host.reportcaret 0 caret
  let target, boxcaret = desktop.showncaret fractional 0
  assert target.slot == 0 && target.node == box.id && target.generation == 7
  assert boxcaret.x == f32 99.5 / 200 && boxcaret.y == f32 23 / 200 && boxcaret.w == f32 0.5 / 200
  let other, _ = desktop.showncaret fractional 1
  assert other.slot == -1
  caret.x = bits 0x7FC00000
  host.reportcaret 0 caret
  let invalid, _ = desktop.showncaret fractional 0
  assert invalid.slot == -1
  assert store.delete 0 box.id
  assert store.put 0 group "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 shallow "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 { id = 4, kind = scene.Box, order = 2, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  host.compose 1 1 50 50 true 1 1 1 false
  let shown = ref host.snapshots[1]
  assert (host.pickframe shown 50 50 (-1)).node == 4
  let hit = host.pickframe shown 50 50 0
  assert hit.slot == 0 && hit.node == 2 && host.scrollnode hit >= 0
  pull hit
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert host.scrollnode hit >= 0
  deep.scrolly = -45
  assert store.put 0 deep "" 0 scene.NoReason == scene.NoReason
  assert store.nodes[host.scrollnode hit].cur[store.SY] == -45
  assert store.put 0 { id = 2, kind = scene.Box, w = 100, h = 100 } "" 0 scene.NoReason == scene.NoReason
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
  assert (encode host.TreeHeader { }).len == host.TREE_HEADER_BYTES
  assert (encode pending.frame.rows[0].tree).len == host.TREE_NODE_BYTES
  assert (encode host.Picture { }).len == host.PICTURE_HEADER_BYTES
  assert host.TREE_HEADER_BYTES + host.TREE_NODES_MAX * host.TREE_NODE_BYTES + 8 <= host.PICTURE
  assert host.PICTURE_MAX >= 2560 * 1600 * 8
  var plain = group
  plain.resource[5] = 77
  assert store.put 1 plain "" 0 scene.NoReason == scene.BadKind
  plain = group
  plain.duration = 40
  assert store.put 1 plain "" 0 scene.NoReason == scene.BadKind
  host.clients[1].cell = 12
  store.stamps[1].cell = 12
  assert store.put 1 { id = 2, kind = scene.Box, w = 100, h = 100, flags = scene.NODE_INPUT | scene.NODE_TOUCH } "" 0 scene.NoReason == scene.NoReason
  assert store.put 0 { id = 7, kind = scene.Box, order = 8, w = 200, h = 200, flags = scene.NODE_INPUT } "" 0 scene.NoReason == scene.NoReason
  var mount = scene.Node { id = 8, kind = scene.Cell, order = 9, w = 100, h = 40, cell = 12 }
  mount.radii[0] = 1000
  mount.radii[2] = 10
  mount.radii[3] = 5
  assert store.put 0 mount "" 0 (host.cellcheck 0 mount) == scene.NoReason
  assert store.put 0 { id = 9, kind = scene.Box, order = 10, x = 40, w = 20, h = 10, flags = scene.NODE_INPUT | scene.NODE_TOUCH } "" 0 scene.NoReason == scene.NoReason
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
  assert (host.pickframe round 91 39.9 (-1)).slot == 0
  assert (host.pickframe round 91 39.7 (-1)).slot == 1
  assert (host.pickframe round 0.05 21 (-1)).slot == 0
  assert (host.pickframe round 0.4 21 (-1)).slot == 1
  let over = host.pickframe round 50 5 (-1)
  let beside = host.pickframe round 150 150 (-1)
  assert over.slot == 0 && over.node == 9 && beside.slot == 0 && beside.node == 7
  assert store.put 0 { id = 1, kind = scene.Cell, w = 10, h = 10, cell = 13 } "" 0 scene.NoReason == scene.BadParent
  multitouch ()
  print "scene_pick: sibling wheel and pointer hits, node replacement, slot reuse, focus across a pending hide, number and kind refusals, fractional picks and a rounded cell's corners passed\n"
}

-- Stretch only the presentation, unwind before moving into the range,
-- then pull past the other edge. The return sample is from AppKit.
fn pull hit std.scene.host.Hit = {
  use std.scene.store std.scene sys.desktop
  let i = scene.host.scrollnode hit
  desktop.wheel hit 0 640 { kind = sys.Wheel, gesture = sys.WHEEL_BEGIN }
  assert store.nodes[i].cur[store.SY] == 0 && store.stretch[0].band.shift == 32
  desktop.wheel hit 0 (-660) { kind = sys.Wheel, gesture = sys.WHEEL_CHANGE }
  assert store.nodes[i].cur[store.SY] == -20 && store.stretch[0].band.shift == 0
  desktop.wheel hit 0 (-820) { kind = sys.Wheel, gesture = sys.WHEEL_CHANGE }
  assert store.nodes[i].cur[store.SY] == -200 && store.stretch[0].band.shift == -32
  desktop.releasepulls { kind = sys.Wheel, gesture = sys.WHEEL_CANCEL }
  let b = ref store.stretch[0].band
  if let t = b.released then {
    scene.elastic.advance b (t + 100ms)
    assert b.shift > -9.169 && b.shift < -9.168
    b.speed = -1200
    scene.elastic.advance b (t + 100ms)
    assert b.shift > -19.827 && b.shift < -19.826
    scene.elastic.advance b (t + 1sec)
    assert b.shift == 0
  } else panic "scene_pick: cancellation left the view stretched\n"
  desktop.wheel hit 0 (-100) { kind = sys.Wheel }
  assert b.shift == -5
  var replacement = store.nodes[i].n
  replacement.scrolly = -75
  assert store.put 0 replacement "" 0 scene.NoReason == scene.NoReason
  assert b.shift == 0 && store.nodes[i].cur[store.SY] == -75
}

-- The f32 whose binary32 bits are v: a NaN or an infinity, which no
-- literal names.
fn bits v u32 -> f32 = if let f = decode f32 (encode v) then f else panic "scene_pick: FAILED: no f32 of bits\n"

-- The overlay, the embedded cell and the ordinary background each
-- receive only what started there, even as the fingers cross.
fn multitouch = {
  use sys.desktop std.scene.host
  desktop.displayw = 200
  desktop.displayh = 200
  host.visible = 0
  var panel = desktop.Panel { }
  var samples = sys.TouchSamples { }
  for i in 0..samples.points.len { samples.points[i] = sys.TouchSample { u32 (i + 1), 50, 20 } }
  let full = desktop.touchframe (ref panel) samples
  let allpoints = desktop.touchmessage (ref panel) samples 1 full.began
  assert panel.direct && full.first.slot == 1 && allpoints.began == 0xFFFF && allpoints.active == 0xFFFF
  samples.points[0].y = 5
  samples.points[1] = sys.TouchSample { 44, 50, 5 }
  samples.points[2] = sys.TouchSample { 45, 150, 150 }
  samples.points[3].id = 0
  let split = desktop.touchframe (ref panel) samples
  let embedded = desktop.touchmessage (ref panel) samples 1 split.began
  let overlay = desktop.touchmessage (ref panel) samples 0 split.began
  assert embedded.began == 0 && embedded.active == 0xFFF1
  assert embedded.points[0].node == 2 && embedded.points[1].node == 0
  assert overlay.began == 2 && overlay.active == 2
  assert overlay.points[1].node == 9 && overlay.points[1].x == 10 && overlay.points[0].x == 0
  host.clients[1].gen = 4
  samples = sys.TouchSamples { }
  let ended = desktop.touchframe (ref panel) samples
  assert ended.recipients[0] && (desktop.touchmessage (ref panel) samples 0 ended.began).active == 0 && !ended.recipients[1] && !panel.direct
  samples.points[0] = sys.TouchSample { 99, 150, 150 }
  let ordinary = desktop.touchframe (ref panel) samples
  assert !panel.direct && ordinary.began == 0
  samples.points[0].x = 50
  samples.points[0].y = 5
  let slide = desktop.touchframe (ref panel) samples
  assert !slide.recipients[0] && !panel.direct
  samples.points[0].id = 100
  let direct = desktop.touchframe (ref panel) samples
  assert panel.direct && direct.first.slot == 0 && direct.began == 1
  desktop.panels[0] = panel
  desktop.forget 0 9
  let back = desktop.touchframe (ref desktop.panels[0]) samples
  assert back.recipients[0] && (desktop.touchmessage (ref desktop.panels[0]) samples 0 back.began).active == 0
  samples.points[0] = sys.TouchSample { 101, 150, 150 }
  let pointer = desktop.touchframe (ref panel) samples
  assert !panel.direct && pointer.first.slot < 0 && pointer.began == 0
}
