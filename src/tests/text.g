-- CPU layout and mask readback in a cell with only its boot console.
-- Overlong A, a surrogate and a value past U+10FFFF each fall back byte by byte.
fn main = {
  outlines ()
  maxoutline ()
  var pixels = arr 37240 byte
  pixels[3] = 73
  std.text.departure.atlas pixels
  let face = std.text.bundled ()
  var glyphs = arr 12 std.text.Glyph
  let empty = std.text.layout face pixels "" glyphs
  assert empty.advance == 0 && empty.count == 0 && empty.right == 0
  let spaces = std.text.layout face pixels "  " glyphs
  assert spaces.advance == 14 && spaces.right == 0
  let line = std.text.layout face pixels "A!" glyphs
  assert line.advance == 14 && line.count == 2 && line.top < 0 && line.right > 7
  assert glyphs[0].id == 33 && glyphs[1].x == 7 && glyphs[1].offset == 1 && glyphs[1].y == -11
  var atlas = arr 16 byte
  atlas[3] = 128
  atlas[15] = 255
  let custom = std.text.Face { 1, 2, 1, 233, 2 }
  var encoded = arr 4 byte
  encoded[0] = 0xC3
  encoded[1] = 0xA9
  encoded[2] = 0xFF
  encoded[3] = 0xC3
  let test = std.text.layout custom atlas encoded glyphs
  assert test.count == 3 && test.advance == 3 && test.left == 0 && test.top == -1 && test.right == 3 && test.bottom == 1
  assert glyphs[0].id == 0 && glyphs[1].id == 1 && glyphs[1].offset == 2 && glyphs[2].offset == 3 && glyphs[2].id == 1
  var bad = arr 10 byte
  bad[0] = 0xC1
  bad[1] = 0x81
  bad[2] = 0xED
  bad[3] = 0xA0
  bad[4] = 0x80
  bad[5] = 0xF4
  bad[6] = 0x90
  bad[7] = 0x80
  bad[8] = 0x80
  bad[9] = 65
  let invalid = std.text.layout face pixels bad glyphs
  assert invalid.count == 10 && invalid.advance == 70
  for i in 0..9 { assert glyphs[i].offset == i && glyphs[i].id == face.count - 1 }
  assert glyphs[9].offset == 9 && glyphs[9].id == 33
  bad[6] = 0x8F
  bad[7] = 0xBF
  bad[8] = 0xBF
  let highest, bytes = std.text.codepoint bad 5
  assert highest == 0x10FFFF && bytes == 4
  var mask = arr 2 byte
  std.text.mask custom atlas 0 mask
  assert mask[0] == 128 && mask[1] == 0
  std.text.mask custom atlas 1 mask
  assert mask[0] == 0 && mask[1] == 255
  print "text: advances, ink, byte offsets, fallback and coverage passed\n"
}

-- The reference coordinates come directly from Inter's default glyf table.
-- Change the first child of eacute to eacute, keeping the sfnt valid.
-- The subset's format 4 cmap has no glyph-ID array. Pointing into
-- a later range-offset word must fail while the font is opened.
fn outlines = {
  var font = arr std.text.inter.SIZE byte
  std.text.inter.bytes font
  let f = try std.text.truetype.open font
  let space = try std.text.truetype.glyph font f 32
  let empty = try std.text.truetype.path font f space
  assert empty.curves.len == 0 && std.text.truetype.advance font f space == 576
  let seg2 = std.text.truetype.be font (f.cmap.off + 6) 2
  assert f.cmap.len == 16 + 4 * seg2
  let entry = f.cmap.off + 16 + 3 * seg2
  for bad in 1..4 {
    font[entry + 1] = byte bad
    if let invalid = std.text.truetype.open font then panic "text: indirect cmap offset"
  }
  font[entry + 1] = 0
  indirectmap ()
  let oid = try std.text.truetype.glyph font f 79
  let o = try std.text.truetype.path font f oid
  let c = o.curves[0]
  assert c.a.x == 784 && c.a.y == 20 && c.b.x == 593 && c.b.y == 20
  assert c.c.x == 443.5 && c.c.y == -72.5
  let accent = try std.text.truetype.glyph font f 233
  let composite = try std.text.truetype.path font f accent
  assert std.text.truetype.advance font f accent == 1194
  var top = f32 0
  for curve in composite.curves {
    top = std.outline.low top (std.outline.low curve.a.y (std.outline.low curve.b.y curve.c.y))
  }
  assert top == -1558
  let off = f.glyf.off + std.text.truetype.be font (f.loca.off + 2 * accent) 2 * 2
  font[off + 12] = 0
  font[off + 13] = byte accent
  if let invalid = std.text.truetype.path font f accent then panic "text: accepted cyclic glyph"
  font[f.loca.off + 2] = 255
  if let invalid = std.text.truetype.open font then panic "text: accepted invalid table"
  std.text.inter.bytes font
  let directory = std.text.truetype.be font 4 2
  for i in 0..directory {
    if std.text.truetype.be font (12 + 16 * i) 4 == 0x676C7966 then font[20 + 16 * i] = 255
  }
  if let invalid = std.text.truetype.open font then panic "text: accepted invalid table"
  std.text.inter.bytes font
  let last = 12 + 16 * (directory - 1)
  assert std.text.truetype.be font last 4 == 0x706F7374
  font[last + 8] = 255
  if let invalid = std.text.truetype.open font then panic "text: accepted invalid unused table"
  print "text: composite, implied point, space, invalid offsets and component cycle passed\n"
}

-- Format 4 with two segments: U+0041..0042 use the two glyphIdArray
-- words (3, 4); U+FFFF is the sentinel. Moving the first entry up one
-- word leaves the first character in bounds but cuts off the second.
fn indirectmap = {
  var table = arr 48 byte
  std.text.inter.unpack table 0 "00000001000000000000000c"
  std.text.inter.unpack table 12 "0004002400000004000400010000"
  std.text.inter.unpack table 26 "0042ffff00000041ffff000000010004000000030004"
  let cm = std.text.truetype.Span { 0, table.len }
  let mapped = try std.text.truetype.cmap4 table cm
  let indirect = std.text.truetype.Face { cmap = mapped, glyphs = 5 }
  assert try std.text.truetype.glyph table indirect 65 == 3
  assert try std.text.truetype.glyph table indirect 66 == 4
  table[41] = 6
  if let invalid = std.text.truetype.cmap4 table cm then panic "text: truncated indirect cmap segment"
}

-- An ink-bearing path with all 256 segments and enough distinct crossings
-- to occupy the last legal resource row. Validate both the bytes and header.
fn maxoutline = {
  var p = std.outline.Path { }
  for n in 0..127 {
    let i = n % 23
    assert std.outline.move p std.outline.Point { 0, f32 (21 * i) }
    assert std.outline.line p std.outline.Point { 52428, f32 (52428 - 2 * i * i) }
    assert std.outline.close p
  }
  assert std.outline.move p std.outline.Point { 0, 1400 }
  assert std.outline.line p std.outline.Point { 52428, 52428 }
  assert std.outline.quad p std.outline.Point { 26214, 27114 } std.outline.Point { 0, 1400 }
  assert std.outline.close p
  var data = arr 24576 byte
  let prepared = try std.outline.prepare p data 0
  let rows = (prepared.end + std.outline.WIDTH - 1) / std.outline.WIDTH
  let size = rows * std.outline.WIDTH * 4
  assert p.curves.len == 256 && rows == std.outline.MAX_ROWS && std.outline.valid data[0..size]
  var desc = std.scene.host.Resource { kind = u32 std.scene.OutlineResource, w = u32 std.outline.WIDTH, h = u32 rows, format = std.scene.FORMAT_RGBA8, size = u64 size }
  assert std.scene.host.resourcecheck desc == std.scene.NoReason
  desc.h = desc.h + 1
  desc.size = desc.size + u64 (std.outline.WIDTH * 4)
  assert std.scene.host.resourcecheck desc == std.scene.BadKind
  print "text: maximal outline " prepared.end " words, " rows " rows admitted; one row larger refused\n"
}
