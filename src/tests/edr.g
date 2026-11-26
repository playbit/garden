-- Color probes for tests/edr.py. Present once and keep the snapshot available.
-- The rects occupy the first row, then a two-texel image at native size
-- and averaged to one pixel, then a glyph with half coverage.
-- INFO follows the resource on the channel. Changing the sender's
-- pixels after admission must leave the submitted texel in the shot.
-- Two adjacent cells submit identical bytes under different descriptors.
-- The odd cell shows opaque green and the even cell shows black at 60/255 alpha.
fn main = {
  let ring = try memcreate std.scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 std.scene.Ring { magic = std.scene.RING_MAGIC, size = u32 std.scene.RING_SIZE }
  let out, inbox = endpoint std.scene.Msg
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgRing, tag = 1 }) (Some ring)
  rect bytes 1 0 0x7C003801B4004000
  rect bytes 2 1 0x3C00000000000000
  rect bytes 3 1 0x38003C003C003C00
  rect bytes 4 2 0x40000001B4004000
  rect bytes 5 2 0xBC003C003C003C00
  rect bytes 11 0 0xFC003C003C003C00
  rect bytes 12 0 0x7D013C003C003C00
  let image = try memcreate 4096
  let pixels = try map image
  store pixels 0 (u64 0x7C003801B4004000)
  store pixels 8 (u64 0xFE01000040000000)
  let hash = sha256 pixels[0..16]
  let r = std.scene.Resource { kind = std.scene.ImageResource, format = std.scene.FORMAT_RGBA16F, w = 2, h = 1, size = 16, hash = hash }
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgResource, resource = r, tag = 1 }) (Some (clone image))
  try send out (encode std.scene.Up { kind = std.scene.MsgInfo })
  let reply = try recv inbox
  assert try std.scene.kind reply == std.scene.MsgInfo
  let info = try decode std.scene.Info reply
  store pixels 0 (u64 0)
  std.scene.put bytes std.scene.Node { id = 6, kind = std.scene.Image, w = 2, h = 1, y = 1, srcw = 2, srch = 1, resource = hash } ""
  std.scene.put bytes std.scene.Node { id = 7, kind = std.scene.Image, x = 2, y = 1, w = 1, h = 1, srcw = 2, srch = 1, resource = hash } ""
  let font = try memcreate 4096
  let atlas = try map font
  store atlas 0 (u32 0x80000000)
  let glyph = sha256 atlas[0..4]
  let f = std.scene.Resource { kind = std.scene.FontResource, format = std.scene.FORMAT_RGBA8, w = 1, h = 1, cellw = 1, cellh = 1, first = 65, count = 1, size = 4, hash = glyph }
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgResource, resource = f, tag = 1 }) (Some font)
  std.scene.put bytes std.scene.Node { id = 8, kind = std.scene.Text, y = 2, color = 0x3800000000004000, textsize = 1, resource = glyph } "A"
  let ramp = try memcreate 4096
  let gray = try map ramp
  store gray 0 (u32 0xFF000000)
  store gray 4 (u32 0xFFFFFFFF)
  store gray 8 (u32 0xFF808080)
  let gradient = sha256 gray[0..12]
  let rampdesc = std.scene.Resource { kind = std.scene.ImageResource, format = std.scene.FORMAT_RGBA8, w = 3, h = 1, size = 12, hash = gradient }
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgResource, resource = rampdesc, tag = 1 }) (Some ramp)
  std.scene.put bytes std.scene.Node { id = 9, kind = std.scene.Image, x = 1, y = 2, w = 1, h = 1, srcw = 2, srch = 1, resource = gradient } ""
  std.scene.put bytes std.scene.Node { id = 10, kind = std.scene.Image, x = 2, y = 2, w = 1, h = 1, srcx = 2, srcw = 1, srch = 1, resource = gradient } ""
  let shared = try memcreate 4096
  let swatch = try map shared
  store swatch 0 (u64 0x3C0000003C000000)
  let name = sha256 swatch[0..8]
  let hdr = info.cell % 2 != 0
  let desc = std.scene.Resource { kind = std.scene.ImageResource, format = (if hdr then std.scene.FORMAT_RGBA16F else std.scene.FORMAT_RGBA8), w = (if hdr then 1 else 2), h = 1, size = 8, hash = name }
  try sendraw out (encode std.scene.Up { kind = std.scene.MsgResource, resource = desc, tag = 1 }) (Some shared)
  std.scene.put bytes std.scene.Node { id = 13, kind = std.scene.Image, x = 3, w = 1, h = 1, srcw = 1, srch = 1, resource = name } ""
  try send out (encode std.scene.Up { kind = std.scene.MsgPresent })
  loop {
    let msg = try recv inbox
    if let kind = std.scene.kind msg then {
      if kind == std.scene.MsgRefused then panic "edr: a color probe was refused\n"
    }
  }
}

fn rect ring view byte, id u32, x i32, color u64 = std.scene.put ring std.scene.Node { id = id, kind = std.scene.Rect, x = x, w = 1, h = 1, color = color } ""
