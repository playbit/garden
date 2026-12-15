-- Color probes for tests/edr.py. Present once and keep the snapshot available.
-- Boxes of a color occupy the first row, then a two-texel image at native size
-- and averaged to one pixel, then a glyph with half coverage.
-- Inter Regular's I has a straight left edge at 180/2048 em. At 256
-- units it starts at 22.5. The group clips out just that half pixel.
-- INFO follows the resource on the channel. Changing the sender's
-- pixels after admission must leave the submitted texel in the shot.
-- Two adjacent cells submit identical bytes under different descriptors.
-- The odd cell shows opaque green and the even cell shows black at 60/255 alpha.
fn main startup cap Mailbox = {
  use std.scene std.text
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = std.mailbox.split scene.Msg startup
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  colorbox bytes 1 0 0x7C003801B4004000
  colorbox bytes 2 1 0x3C00000000000000
  colorbox bytes 3 1 0x38003C003C003C00
  colorbox bytes 4 2 0x40000001B4004000
  colorbox bytes 5 2 0xBC003C003C003C00
  colorbox bytes 11 0 0xFC003C003C003C00
  colorbox bytes 12 0 0x7D013C003C003C00
  let image = try memcreate 4096
  let pixels = try map image
  store pixels 0 (u64 0x7C003801B4004000)
  store pixels 8 (u64 0xFE01000040000000)
  let hash = sha256 pixels[0..16]
  let r = scene.Resource { kind = scene.ImageResource, format = scene.FORMAT_RGBA16F, w = 2, h = 1, size = 16, hash = hash }
  try sendraw out (encode scene.Up { kind = scene.MsgResource, resource = r, tag = 1 }) (Some (clone image))
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let reply = try recv inbox
  assert try scene.kind reply == scene.MsgInfo
  let info = try decode scene.Info reply
  store pixels 0 (u64 0)
  imagebox bytes 6 0 1 2 0 2 hash
  imagebox bytes 7 2 1 1 0 2 hash
  text.fontinit ()
  let id = try text.truetype.glyph text.inter.FONT text.face (u32 "I"[0])
  let glyph = encode scene.Placement { u32 id, 0, 128 * 64 }
  scene.put bytes { id = 8, kind = scene.Group, y = 2, w = 1, h = 1 } ""
  scene.put bytes { id = 14, parent = 8, kind = scene.GlyphRun, x = -22, w = 64, h = 256, em = 256, weight = 16384, color = 0x3800000000004000, textsize = u32 glyph.len, resource = text.fontname } glyph
  let ramp = try memcreate 4096
  let gray = try map ramp
  store gray 0 (u32 0xFF000000)
  store gray 4 (u32 0xFFFFFFFF)
  store gray 8 (u32 0xFF808080)
  let gradient = sha256 gray[0..12]
  let rampdesc = scene.Resource { kind = scene.ImageResource, format = scene.FORMAT_RGBA8, w = 3, h = 1, size = 12, hash = gradient }
  try sendraw out (encode scene.Up { kind = scene.MsgResource, resource = rampdesc, tag = 1 }) (Some ramp)
  imagebox bytes 9 1 2 1 0 2 gradient
  imagebox bytes 10 2 2 1 2 1 gradient
  let shared = try memcreate 4096
  let swatch = try map shared
  store swatch 0 (u64 0x3C0000003C000000)
  let name = sha256 swatch[0..8]
  let hdr = info.cell % 2 != 0
  let desc = scene.Resource { kind = scene.ImageResource, format = (if hdr then scene.FORMAT_RGBA16F else scene.FORMAT_RGBA8), w = (if hdr then 1 else 2), h = 1, size = 8, hash = name }
  try sendraw out (encode scene.Up { kind = scene.MsgResource, resource = desc, tag = 1 }) (Some shared)
  imagebox bytes 13 3 0 1 0 1 name
  try send out (encode scene.Up { kind = scene.MsgPresent })
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then {
      if kind == scene.MsgRefused then panic "edr: a color probe was refused\n"
    }
  }
}

-- A unit of color at x of the first row.
fn colorbox ring view byte, id u32, x f32, color u64 = std.scene.put ring { id = id, kind = std.scene.Box, x = x, w = 1, h = 1, color = color } ""

-- An image box one unit high at x, y, w wide, showing the pixels sx to
-- sx + sw of the first row of the image named hash.
fn imagebox ring view byte, id u32, x f32, y f32, w f32, sx f32, sw f32, hash arr 32 byte = {
  var n = std.scene.Node { id = id, kind = std.scene.Box, paint = std.scene.ImagePaint, x = x, y = y, w = w, h = 1, resource = hash }
  n.source[0] = sx
  n.source[2] = sw
  n.source[3] = 1
  std.scene.put ring n ""
}
