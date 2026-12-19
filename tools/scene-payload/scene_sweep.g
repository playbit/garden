-- Fresh boot with no frame storage. The highest possible scene and
-- node come first. At most one packet is live during the entire sweep.
fn main = {
  use std.scene std.scene.store
  std.text.fontinit ()
  store.make (store.SCENES - 1)
  var n = tests.scene_dense.glyph ()
  let bytes = arr 256 byte
  print "payload empty\n"
  n.id = u32 store.NODES
  assert store.put 6 n bytes 0 scene.NoReason == scene.NoReason
  print "payload high\n"
  assert store.delete 6 n.id
  let start = cpuTicks ()
  for k in 0..store.SCENES {
    for j in 0..store.NODES {
      n.id = u32 (j + 1)
      assert store.put k n bytes 0 scene.NoReason == scene.NoReason
      assert store.delete k n.id
    }
  }
  let end = cpuTicks ()
  print "payload swept ns per pair " ((end - start) * 1000000000 / cpuHz () / store.NODES / store.SCENES) "\n"
  -- All the ids of one scene can also hold two crops each. Remove
  -- one crop from every box, then remove the second in reverse order.
  var pixels = arr 64 byte
  let image = store.Resource { kind = u32 scene.ImageResource, w = 4, h = 4, format = scene.FORMAT_RGBA8, size = 64, hash = sha256 pixels }
  assert (store.admit 0 image pixels true).i >= 0
  var box = scene.Node { kind = scene.Box, paint = scene.ImagePaint, resource = image.hash }
  box.source[2] = 2
  box.source[3] = 2
  var crop = scene.State { fields = scene.STATE_SOURCE }
  for j in 0..4 { crop.source[j] = 2 }
  for j in 0..store.NODES {
    box.id = u32 (store.NODES - j)
    assert store.put 0 box "" 0 scene.NoReason == scene.NoReason
    crop.id = box.id
    crop.state = scene.STATE_PRESS
    assert store.state 0 crop == scene.NoReason
    crop.state = scene.STATE_HOVER
    crop.source[0] = f32 (j % 2)
    assert store.state 0 crop == scene.NoReason
    crop.source[0] = 2
  }
  print "payload crops full\n"
  for j in 0..store.NODES {
    assert store.state 0 { id = u32 (store.NODES - j), state = scene.STATE_PRESS } == scene.NoReason
  }
  for j in 0..store.NODES {
    let id = u32 (j + 1)
    let _ = store.point 0 id 0
    assert (store.shown j).source[0] == f32 (1 - j % 2)
    assert store.state 0 { id = id, state = scene.STATE_HOVER } == scene.NoReason
    assert (store.shown j).source[0] == 0
  }
  print "payload sweep ok\n"
}
