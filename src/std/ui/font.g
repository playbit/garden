-- The font as a FONT resource, sent on ch: its hash is the name text
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = sendasset ch (asset ())

fn asset -> Asset = {
  use std.text.departure
  let obj = try memcreate departure.PAGES
  let px = try map obj
  departure.atlas px
  let hash = sha256 px[0..departure.BYTES]
  let r = scene.Resource { kind = scene.FontResource, format = scene.FORMAT_RGBA8, w = u32 departure.W, h = u32 departure.CELLH, cellw = u32 departure.CELLW, cellh = u32 departure.CELLH, first = 32, count = 95, size = u64 departure.BYTES, hash = hash }
  Asset { r, obj }
}

-- Give the compositor a face through the ordinary content-named resource channel.
fn color bytes str -> Asset = {
  let object = try memcreate ((bytes.len + 4095) / 4096 * 4096)
  let dst = try map object
  wgpu.blit dst 0 bytes 0 bytes.len
  Asset { scene.Resource { kind = scene.ColorFontResource, size = u64 bytes.len, hash = sha256 bytes }, object }
}
