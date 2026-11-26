-- CPU layout and mask readback in a cell with only its boot console.
-- Overlong A, a surrogate and a value past U+10FFFF each fall back byte by byte.
fn main = {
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
