-- Compose two independent frames. Replace a head node without traversing
-- its siblings. Build in descending id order for the same reason.
global frames arr 2 std.scene.store.Frame

const RED u64 = 0x3C00000000003C00

fn snapshot index int, scenes int = {
  use std.scene.store
  let f = ref frames[index]
  store.open f (index + 1) 1 1 1
  for k in 0..scenes { store.place f k std.paint.Clip { 0, 0, 1280, 800, 0 } 0 }
}

fn run scenes int, count int, glyphs int, size int = {
  use std.scene std.scene.store
  let box = scene.Node { kind = scene.Box, id = 1, w = 10, h = 10, color = RED }
  var run = scene.Node { kind = scene.GlyphRun, id = 1, w = 10, h = 10, em = 12, color = RED, resource = std.text.fontname, textsize = u32 size, saidsize = u32 (size - 12) }
  var bytes = arr 256 byte
  for j in 12..256 { bytes[j] = 65 }
  let total = count * scenes
  let rounds = if scenes == 1 then 100 else 10
  let start = cpuTicks ()
  for k in 0..scenes {
    store.make k
    for j in 0..count {
      let id = count - j
      var n = if id <= glyphs then run else box
      n.id = u32 id
      assert store.put k n bytes 0 scene.NoReason == scene.NoReason
    }
  }
  let made = cpuTicks ()
  snapshot 0 scenes
  snapshot 1 scenes
  assert frames[1].rows.len == total
  let before = cpuTicks ()
  for j in 0..10000 {
    let n = if j % 2 == 0 then box else run
    assert store.put 0 n bytes 0 scene.NoReason == scene.NoReason
  }
  let after = cpuTicks ()
  assert store.put 0 (if glyphs == 0 then box else run) bytes 0 scene.NoReason == scene.NoReason
  let placing = cpuTicks ()
  for j in 0..rounds { snapshot (j % 2) scenes }
  let placed = cpuTicks ()
  for k in 0..scenes {
    for j in 0..count { assert store.delete k (u32 (j + 1)) }
  }
  let gone = cpuTicks ()
  print "payload " total " glyphs " (glyphs * scenes) " bytes " (size * glyphs * scenes) " make+put/reuse/place/delete ns " ((made - start) * 1000000000 / cpuHz () / total) " " ((after - before) * 100000 / cpuHz ()) " " ((placed - placing) * 1000000000 / cpuHz () / rounds) " " ((gone - placed) * 1000000000 / cpuHz () / total) "\n"
}

fn main = {
  use std.scene std.scene.store
  std.text.fontinit ()
  run 1 32 0 16
  run 1 4096 0 16
  run 1 4096 2048 64
  run 1 4096 4096 64
  run 7 4096 0 16
  run 7 4096 2867 64
  run 7 4096 4096 256
  let n = scene.Node { id = 1, kind = scene.Box, color = RED }
  assert store.put 0 n "" 0 scene.NoReason == scene.NoReason
  assert store.state 0 { id = 1, state = scene.STATE_HOVER, fields = scene.STATE_COLOR } == scene.NoReason
  assert store.state 0 { id = 1, state = scene.STATE_PRESS, fields = scene.STATE_COLOR, color = RED } == scene.NoReason
  assert store.point 0 1 1 && (store.shown 0).color == RED
  assert store.state 0 { id = 1, state = scene.STATE_PRESS } == scene.NoReason
  assert (store.shown 0).color == 0
  snapshot 0 1
  let old = frames[1].rows[28671].tree
  assert old.node.textsize == 256 && old.text[255] == 65
  assert frames[1].rows[0].tree.text[12] == 65
  assert frames[0].rows[0].tree.text[12] == 0
  paints ()
  print "payload: ok\n"
}

-- The same box can carry a colour and a crop on different states.
-- Inapplicable press still wins over hover. Replacing the box twice
-- must not let a packet, a crop or the old colour follow its id.
fn paints = {
  use std.scene std.scene.store
  var bytes = arr 64 byte
  let image = store.Resource { kind = u32 scene.ImageResource, w = 4, h = 4, format = scene.FORMAT_RGBA8, size = 64, hash = sha256 bytes }
  assert (store.admit 0 image bytes true).i >= 0
  var box = scene.Node { id = 1, kind = scene.Box, paint = scene.ImagePaint, resource = image.hash }
  box.source[2] = 2
  box.source[3] = 2
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  var crop = scene.State { id = 1, state = scene.STATE_PRESS, fields = scene.STATE_SOURCE }
  for j in 0..4 { crop.source[j] = 2 }
  assert store.state 0 crop == scene.NoReason && (store.shown 0).source[0] == 2
  let color = scene.Node { id = 1, kind = scene.Box, color = RED }
  assert store.put 0 color "" 0 scene.NoReason == scene.NoReason && (store.shown 0).color == RED
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason && (store.shown 0).source[0] == 2
  assert store.state 0 { id = 1, state = scene.STATE_PRESS } == scene.NoReason
  assert (store.shown 0).source[0] == 0
  assert store.put 0 color "" 0 scene.NoReason == scene.NoReason && (store.shown 0).color == 0
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  assert store.state 0 crop == scene.NoReason
  crop.state = scene.STATE_HOVER
  crop.source[0] = 1
  assert store.state 0 crop == scene.NoReason && (store.shown 0).source[0] == 2
  assert store.point 0 1 0 && (store.shown 0).source[0] == 1
  assert store.put 0 { id = 1, kind = scene.GlyphRun, resource = std.text.fontname, em = 12, textsize = 12 } bytes 0 scene.NoReason == scene.NoReason
  assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
  let _ = store.point 0 1 1
  assert (store.shown 0).source[0] == 0
}
