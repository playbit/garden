-- CPU layout and mask readback in a cell with only its boot console.
-- Overlong A, a surrogate and a value past U+10FFFF each fall back byte by byte.
-- The fixed-cell cases lay out on a face of code points 32 to 126 in
-- cells of 3 by 4, the baseline under row 2, its ink one pixel of A at
-- row 0, column 1 and one of ! at row 2, column 1; a cell's pixel at
-- row y, column x is at ((y * 95 + id) * 3 + x) * 4.
fn main = {
  use std.text
  shaped "AV" "AV"
  shaped "office" "office"
  shaped "arrow" "->"
  shaped "accent" "x́"
  shaped "stack" "x́́"
  shaped "context" "I->"
  shaped "chained" "[AVATAR] A  (  Affine) :-) <-0 <-"
  shaped "compose" "í"
  shaped "arrowmark" "->́"
  shaped "shy" "a­V"
  shaped "shylig" "-­>"
  shaped "shymark" "x­́"
  shaped "diaeresis" "Ä"
  shaped "missingcmap" "Ć"
  shaped "aringacute" "Ǻ"
  shaped "reordered" "ḉ"
  shaped "ordered" "ḉ"
  shaped "reorderedcomposite" "ḉ"
  shaped "unblocked" "ȩ́"
  shaped "blocked" "a̅́"
  shaped "aliasmark" "x́"
  shaped "joiner" "ć͏̧"
  shaped "joinerlig" "-͏>"
  shaped "joinedtail" "->͏"
  shaped "vector" "x⃗"
  shaped "zwspace" "x​x"
  shaped "wordjoin" "x⁠x"
  shaped "bom" "x﻿x"
  shaped "zwlig" "-​>"
  shaped "nonjoin" "-‌>"
  shaped "zwjoin" "-‍>"
  shaped "zwmark" "x‍́"
  shaped "nonjoinmark" "x‌́"
  shaped "variant" "x︎"
  shaped "controlmark" "x⁠́"
  shaped "marks32" "x̧̧̧̧̧̧̧̧̧̧̧̧̧̧̧̧́́́́́́́́́́́́́́́́"
  shaped "marks33" "x̧̧̧̧̧̧̧̧̧̧̧̧̧̧̧̧́́́́́́́́́́́́́́́́́"
  shaped "arrows" "->->-->=><-->"
  shaped "arrowmarks" "->́->͏->́ á̧́́"
  shaped "empty" ""
  outlines ()
  fontoutlines ()
  maxoutline ()
  let face = text.Face { 3, 4, 3, 32, 95 }
  var pixels = arr 4560 byte
  pixels[((0 * 95 + 33) * 3 + 1) * 4 + 3] = 255
  pixels[((2 * 95 + 1) * 3 + 1) * 4 + 3] = 255
  var glyphs = arr 12 text.Glyph
  let empty = text.layout face pixels "" glyphs
  assert empty.advance == 0 && empty.count == 0 && empty.right == 0
  let spaces = text.layout face pixels "  " glyphs
  assert spaces.advance == 6 && spaces.right == 0
  let line = text.layout face pixels "A!" glyphs
  assert line.advance == 6 && line.count == 2 && line.left == 1 && line.top == -3 && line.right == 5 && line.bottom == 0
  assert glyphs[0].id == 33 && glyphs[1].x == 3 && glyphs[1].offset == 1 && glyphs[1].y == -3
  var atlas = arr 16 byte
  atlas[3] = 128
  atlas[15] = 255
  let custom = text.Face { 1, 2, 1, 233, 2 }
  var encoded = arr 4 byte
  encoded[0] = 0xC3
  encoded[1] = 0xA9
  encoded[2] = 0xFF
  encoded[3] = 0xC3
  let test = text.layout custom atlas encoded glyphs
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
  shaped "malformed" bad
  shaped "truncated" encoded
  let invalid = text.layout face pixels bad glyphs
  assert invalid.count == 10 && invalid.advance == 30
  for i in 0..9 { assert glyphs[i].offset == i && glyphs[i].id == face.count - 1 }
  assert glyphs[9].offset == 9 && glyphs[9].id == 33
  bad[6] = 0x8F
  bad[7] = 0xBF
  bad[8] = 0xBF
  let highest, bytes = text.codepoint bad 5
  assert highest == 0x10FFFF && bytes == 4
  var mask = arr 2 byte
  text.mask custom atlas 0 mask
  assert mask[0] == 128 && mask[1] == 0
  text.mask custom atlas 1 mask
  assert mask[0] == 0 && mask[1] == 255
  print "text: advances, ink, byte offsets, fallback and coverage passed\n"
  long ()
}

-- The reference coordinates come directly from Inter's default glyf table.
-- Change the first child of eacute to eacute, keeping the sfnt valid.
fn outlines = {
  use std.text.truetype std.text std.text.inter std.wgpu
  var font = arr inter.SIZE byte
  wgpu.blit font 0 inter.FONT 0 font.len
  let f = try truetype.open font
  let space = try truetype.glyph font f 32
  let empty = try truetype.path font f space 0
  assert empty.curves.len == 0 && truetype.advance font f space == 576
  indirectmap ()
  let oid = try truetype.glyph font f 79
  let o = try truetype.path font f oid 0
  let c = o.curves[0]
  assert c.a.x == 784 && c.a.y == 20 && c.b.x == 593 && c.b.y == 20
  assert c.c.x == 443.5 && c.c.y == -72.5
  let accent = try truetype.glyph font f 233
  let composite = try truetype.path font f accent 0
  assert truetype.advance font f accent == 1194
  var top = f32 0
  for curve in composite.curves {
    top = std.outline.low top (std.outline.low curve.a.y (std.outline.low curve.b.y curve.c.y))
  }
  assert top == -1558
  let off = f.glyf.off + truetype.be font (f.loca.off + 2 * accent) 2 * 2
  font[off + 12] = 0
  font[off + 13] = byte accent
  if let _ = truetype.path font f accent 0 then panic "text: accepted cyclic glyph"
  font[f.loca.off + 2] = 255
  if let _ = truetype.open font then panic "text: accepted invalid table"
  wgpu.blit font 0 inter.FONT 0 font.len
  let directory = truetype.be font 4 2
  for i in 0..directory {
    if truetype.be font (12 + 16 * i) 4 == 0x676C7966 then font[20 + 16 * i] = 255
  }
  if let _ = truetype.open font then panic "text: accepted invalid table"
  wgpu.blit font 0 inter.FONT 0 font.len
  let last = 12 + 16 * (directory - 1)
  assert truetype.be font last 4 == 0x706F7374
  font[last + 8] = 255
  if let _ = truetype.open font then panic "text: accepted invalid unused table"
  print "text: composite, implied point, space, invalid offsets and component cycle passed\n"
}

-- Format 4 with two segments: U+0041..0042 use the two glyphIdArray
-- words (3, 4); U+FFFF is the sentinel. Moving the first entry up one
-- word leaves the first character in bounds but cuts off the second.
fn indirectmap = {
  use std.text.truetype
  var table = arr 48 byte
  table[3] = 1
  table[11] = 12
  table[13] = 4
  table[15] = 36
  table[19] = 4
  table[21] = 4
  table[23] = 1
  table[27] = 66
  table[28] = 255
  table[29] = 255
  table[33] = 65
  table[34] = 255
  table[35] = 255
  table[39] = 1
  table[41] = 4
  table[45] = 3
  table[47] = 4
  let cm = truetype.Span { 0, table.len }
  let mapped = try truetype.cmap4 table cm
  let indirect = truetype.Face { cmap = mapped, glyphs = 5 }
  assert try truetype.glyph table indirect 65 == 3
  assert try truetype.glyph table indirect 66 == 4
  table[41] = 2
  if let _ = truetype.cmap4 table cm then panic "text: cmap overlapped range offsets"
  table[41] = 6
  if let _ = truetype.cmap4 table cm then panic "text: truncated indirect cmap segment"
}

-- An ink-bearing path with all 256 segments and enough distinct crossings
-- to occupy the last legal resource row. Validate both the bytes and header.
fn maxoutline = {
  use std.outline std.scene.store std.scene
  var p = outline.Path { }
  for n in 0..127 {
    let i = n % 23
    assert outline.move p outline.Point { 0, f32 (21 * i) }
    assert outline.line p outline.Point { 52428, f32 (52428 - 2 * i * i) }
    assert outline.close p
  }
  assert outline.move p outline.Point { 0, 1400 }
  assert outline.line p outline.Point { 52428, 52428 }
  assert outline.quad p outline.Point { 26214, 27114 } outline.Point { 0, 1400 }
  assert outline.close p
  var data = arr 24576 byte
  let prepared = try outline.prepare p data 0
  let rows = (prepared.end + outline.WIDTH - 1) / outline.WIDTH
  let size = rows * outline.WIDTH * 4
  assert p.curves.len == 256 && rows == outline.MAX_ROWS && outline.valid data[0..size]
  var desc = store.Resource { kind = u32 scene.OutlineResource, w = u32 outline.WIDTH, h = u32 rows, format = scene.FORMAT_RGBA8, size = u64 size }
  assert store.resourcecheck desc == scene.NoReason
  desc.h = desc.h + 1
  desc.size = desc.size + u64 (outline.WIDTH * 4)
  assert store.resourcecheck desc == scene.BadKind
  print "text: maximal outline " prepared.end " words, " rows " rows admitted; one row larger refused\n"
}

-- A text of one letter under 32,767 marks and one of 32,767 arrows,
-- each a ligature, are shaped in the time of their length: either was
-- the square of it, 7.7 s and 1.5 s, when each mark walked back to its
-- letter and each ligature moved every glyph after it.
fn long = {
  for i in 0..runs.len { runs[i] = if i == 0 then 97 else if i % 2 == 1 then 0xCC else 0x81 }
  var t0 = cpuTicks ()
  var r = std.text.shape runs[0..runs.len] 0
  let marks = (cpuTicks () - t0) * 1000 / cpuHz ()
  assert r.glyphs.len == 32767 && r.glyphs[32766].cluster == 0 && r.glyphs[32766].dy > r.glyphs[32765].dy && r.advance == r.glyphs[0].advance
  for i in 0..runs.len - 1 { runs[i] = if i % 2 == 0 then 45 else 62 }
  t0 = cpuTicks ()
  r = std.text.shape runs[0..runs.len - 1] 0
  let arrows = (cpuTicks () - t0) * 1000 / cpuHz ()
  assert r.glyphs.len == 32767 && r.glyphs[32766].cluster == 65532 && r.glyphs[1].id == r.glyphs[32766].id
  assert marks < 2000 && arrows < 500
  print "text: 32,767 marks on a letter shaped in " marks " ms and 32,767 arrows in " arrows " ms\n"
}

global runs arr 65535 byte = arr 65535 byte

-- Machine-readable output for tests/text-shape.py; design units, y upwards.
fn shaped name str, s str = {
  let r = std.text.shape s 0
  print "shape " name
  for g in r.glyphs { print " " g.id "," g.cluster "," g.advance "," g.dx "," g.dy }
  print "\n"
}

-- Every glyph ID admitted on the wire must fit the outline preparer.
fn fontoutlines = {
  use std.text
  text.fontinit ()
  var scratch = arr std.outline.MAX_ROWS_BYTES byte
  var count = 0
  for id in 0..text.face.glyphs {
    var path = try text.truetype.path text.inter.FONT text.face id 0
    if path.curves.len == 0 then continue
    try std.outline.prepare path scratch 0
    count = count + 1
  }
  print "text: " count " ink-bearing outlines in the bundled face prepared\n"
}
