type Shape = rec name arr 32 byte, bounds std.outline.Bounds

global shapes buffer 36 Shape

fn acquire = {
  use std.outline std.ui std.scene
  var pos = 0
  for _ in 0..36 {
    let t = cpuTicks ()
    let bounds, words = record (ref pos)
    work = work + cpuTicks () - t
    let size = (8 + words.len + 1023) / 1024 * 1024
    let obj = try memcreate ((size + 4095) / 4096 * 4096)
    let bytes = try map obj
    store bytes 0 (u32 2)
    store bytes 4 (u32 (2 + words.len / 4))
    std.blit bytes[8..8 + words.len] words
    let h = cpuTicks ()
    let hash = sha256 bytes[0..size]
    hashes = hashes + cpuTicks () - h
    let r = scene.Resource { kind = scene.OutlineResource, w = 256, h = u32 (size / 1024), format = scene.FORMAT_RGBA8, size = u64 size, hash = hash }
    push ui.assets ui.Asset { r, clone obj }
    push shapes Shape { hash, bounds }
  }
  assert pos == DATA.len
}

fn draw i int, size int, color u64 = {
  if shapes.len == 0 then acquire ()
  std.ui.vector.draw shapes[i].name size size color
  std.ui.els[std.ui.count - 1].srcx = i
}
