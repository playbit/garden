-- Untimed. Give every packet in both full frames a distinct final
-- word, reuse every id and empty the store before reading either frame.
fn main = {
  use std.scene std.scene.store tests.scene_payload
  std.text.fontinit ()
  var bytes = arr 256 byte
  let total = store.SCENES * store.NODES
  for generation in 0..2 {
    for k in 0..store.SCENES {
      store.make k
      var n = scene.Node { kind = scene.GlyphRun, w = 10, h = 10, em = 12, resource = std.text.fontname, flags = scene.NODE_INPUT, textsize = 256, saidsize = 244 }
      for j in 0..store.NODES {
        n.id = u32 (store.NODES - j)
        store bytes 252 (u32 (generation * total + k * store.NODES + int n.id))
        assert store.put k n bytes 0 scene.NoReason == scene.NoReason
      }
      n.id = u32 store.NODES
      n.textsize = 257
      assert store.put k n bytes 0 scene.NoReason == scene.BadText
      n.id = n.id + 1
      assert store.put k n bytes 0 scene.NoReason == scene.BadId
    }
    scene_payload.snapshot generation store.SCENES
    for k in 0..store.SCENES { store.clearnodes k }
  }
  for generation in 0..2 {
    let f = ref scene_payload.frames[generation]
    assert f.rows.len == total
    f.drawn = total
    f.above = total
    assert store.pick f 1 1 (-1) == total - 1
    for i in 0..total {
      let row = f.rows[i].tree
      assert load u32 row.text 252 == u32 (generation * total + i + 1)
    }
  }
  print "scene_capacity: both full frames retained all 57344 packets\n"
}
