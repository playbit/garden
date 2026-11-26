-- The font as a FONT resource, sent on ch: its hash is the name text
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = sendasset ch (asset ())

fn asset -> Asset = {
  let obj = try memcreate std.text.departure.PAGES
  let px = try map obj
  std.text.departure.atlas px
  let hash = sha256 px[0..std.text.departure.BYTES]
  let r = scene.Resource { kind = scene.FontResource, format = scene.FORMAT_RGBA8, w = u32 std.text.departure.W, h = u32 std.text.departure.CELLH, cellw = u32 std.text.departure.CELLW, cellh = u32 std.text.departure.CELLH, first = 32, count = 95, size = u64 std.text.departure.BYTES, hash = hash }
  Asset { r, obj }
}
