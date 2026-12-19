-- One boot. Vary spacing independently of live count and highest id.
-- Freeze both frames before measuring each distribution. Check the word
-- at the far end of every packet after clearing all seven scenes.
fn spread count int, top int, stride int = {
  use std.scene std.scene.store tests.scene_payload
  var n = glyph ()
  var bytes = arr 256 byte
  let start = cpuTicks ()
  for k in 0..store.SCENES {
    for j in 0..count {
      n.id = u32 (top - j * stride)
      store bytes 252 (u32 k * 4096 + n.id)
      assert store.put k n bytes 0 scene.NoReason == scene.NoReason
    }
  }
  let made = cpuTicks ()
  for f in 0..2 { scene_payload.snapshot f store.SCENES }
  let rounds = if count < 4096 then 100 else 10
  let begin = cpuTicks ()
  for j in 0..rounds { scene_payload.snapshot (j % 2) store.SCENES }
  let end = cpuTicks ()
  print "payload count " count " top " top " stride " stride " put ns " ((made - start) * 1000000000 / cpuHz () / count / store.SCENES) " place us " ((end - begin) * 1000000 / cpuHz () / rounds) "\n"
  for k in 0..store.SCENES { store.clearnodes k }
  for f in 0..2 {
    let frame = ref scene_payload.frames[f]
    assert frame.rows.len == count * store.SCENES
    for i in 0..frame.rows.len {
      let expected = (i / count) * 4096 + top - (count - 1 - i % count) * stride
      assert load u32 frame.rows[i].tree.text 252 == u32 expected
    }
  }
}

fn glyph -> std.scene.Node = std.scene.Node { kind = std.scene.GlyphRun, em = 12, resource = std.text.fontname, w = 10, h = 10, textsize = 256, saidsize = 244 }

-- Alternate id 1 and 2, so each removal moves the other payload.
-- Repeat with the last slot instead. Both ids stay at the head of
-- the same short sibling list.
fn churn = {
  use std.scene std.scene.store tests.scene_payload
  var n = glyph ()
  var bytes = arr 256 byte
  let rounds = 50000
  for id in 1..3 {
    n.id = u32 id
    store bytes 252 n.id
    assert store.put 0 n bytes 0 scene.NoReason == scene.NoReason
  }
  let start = cpuTicks ()
  for j in 0..rounds {
    store bytes 252 (u32 j)
    assert store.put 0 n bytes 0 scene.NoReason == scene.NoReason
  }
  let replaced = cpuTicks ()
  for j in 0..rounds {
    store bytes 252 (u32 j)
    assert store.delete 0 n.id
    assert store.put 0 n bytes 0 scene.NoReason == scene.NoReason
  }
  let tail = cpuTicks ()
  for j in 0..rounds {
    n.id = u32 (1 + j % 2)
    store bytes 252 (u32 j)
    assert store.delete 0 n.id
    assert store.put 0 n bytes 0 scene.NoReason == scene.NoReason
  }
  let swapped = cpuTicks ()
  scene_payload.snapshot 0 1
  for i in 0..2 {
    assert load u32 scene_payload.frames[0].rows[i].tree.text 252 == u32 (rounds - 2 + i)
  }
  var pixels = arr 64 byte
  let image = store.Resource { kind = u32 scene.ImageResource, w = 4, h = 4, format = scene.FORMAT_RGBA8, size = 64, hash = sha256 pixels }
  assert (store.admit 0 image pixels true).i >= 0
  var box = scene.Node { id = 1, kind = scene.Box, paint = scene.ImagePaint, resource = image.hash }
  box.source[2] = 2
  box.source[3] = 2
  var crop = scene.State { id = 1, state = scene.STATE_PRESS, fields = scene.STATE_SOURCE }
  for j in 0..4 { crop.source[j] = 2 }
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  let before = cpuTicks ()
  for _ in 0..rounds {
    assert store.state 0 crop == scene.NoReason
    assert store.state 0 { id = 1, state = scene.STATE_PRESS } == scene.NoReason
  }
  let after = cpuTicks ()
  print "payload ns replace tail swap crop-pair " ((replaced - start) * 1000000000 / cpuHz () / rounds) " " ((tail - replaced) * 1000000000 / cpuHz () / rounds) " " ((swapped - tail) * 1000000000 / cpuHz () / rounds) " " ((after - before) * 1000000000 / cpuHz () / rounds) "\n"
  -- Move the box over a deleted glyph. A refused crop can't displace
  -- the old crop. Removing press must leave hover on the moved box.
  assert store.state 0 crop == scene.NoReason
  crop.state = scene.STATE_HOVER
  crop.source[0] = 1
  assert store.state 0 crop == scene.NoReason
  assert store.delete 0 2
  crop.source[0] = 4
  assert store.state 0 crop == scene.BadSource
  assert store.point 0 1 1 && (store.shown 0).source[0] == 2
  assert store.state 0 { id = 1, state = scene.STATE_PRESS } == scene.NoReason
  assert (store.shown 0).source[0] == 1
  scene_payload.snapshot 1 1
  store.clearnodes 0
  assert scene_payload.frames[1].rows[0].tree.node.source[0] == 1
  assert load u32 scene_payload.frames[0].rows[0].tree.text 252 == u32 (rounds - 2)
}

-- Exactly 1 MiB of lists and the remaining 4,092 ids as glyphs in
-- every scene. Replacing a list at capacity still fits.
fn canvases = {
  use std.scene std.scene.store tests.scene_list tests.scene_payload
  scene_list.dots 1364 1
  let placements = arr 60 byte
  scene_list.add { kind = scene.GlyphRun, resource = std.text.fontname, em = 12 } placements
  assert scene_list.end == scene.LIST_MAX
  var n = glyph ()
  var bytes = arr 256 byte
  for k in 0..store.SCENES {
    for j in 0..store.NODES {
      n.id = u32 (store.NODES - j)
      if n.id > 4 then {
        store bytes 252 (u32 k * 4096 + n.id)
        assert store.put k n bytes 0 scene.NoReason == scene.NoReason
      } else {
        assert store.put k { id = n.id, kind = scene.Canvas } "" 0 scene.NoReason == scene.NoReason
        assert store.list k n.id scene_list.draws 0 scene_list.end == scene.NoReason
      }
    }
    assert store.list k 1 scene_list.draws 0 scene_list.end == scene.NoReason
    assert store.put k { id = 5, kind = scene.Canvas } "" 0 scene.NoReason == scene.NoReason
    assert store.list k 5 scene_list.draws 0 scene.NODE_BYTES == scene.BadFull
    n.id = 5
    assert store.put k n bytes 0 scene.NoReason == scene.NoReason
    assert store.lists[k].live == store.LISTS
  }
  for f in 0..2 { scene_payload.snapshot f store.SCENES }
  print "payload lists full\n"
  for k in 0..store.SCENES { store.clearnodes k }
  for f in 0..2 {
    let frame = ref scene_payload.frames[f]
    assert frame.rows.len == store.NODES * store.SCENES
    for i in 0..frame.rows.len {
      if i % store.NODES < 4 then assert frame.rows[i].tree.node.kind == scene.Canvas
      else assert load u32 frame.rows[i].tree.text 252 == u32 (i + 1)
    }
  }
}

fn main = {
  use std.scene std.scene.store
  std.text.fontinit ()
  for k in 0..store.SCENES { store.make k }
  print "payload empty\n"
  spread 1 1 1
  spread 1 4096 1
  spread 256 4096 1
  spread 256 4096 16
  churn ()
  spread 4096 4096 1
  print "payload cleared\n"
  canvases ()
  print "payload dense ok\n"
}
