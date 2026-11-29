-- Console reference for tests/text_weight.py. Print original contour points
-- before implied points or rasterization, in 1/1024 of a font unit.
fn main = {
  invalid ()
  instance 100
  instance 122
  instance 175
  instance 250
  instance 310
  instance 400
  instance 550
  instance 900
  print "weight: prepared all instances\n"
}

fn instance weight int = {
  let coord = std.text.variation.coord weight
  print "weight " weight " " coord "\n"
  let run = std.text.shape "AV office -> x́́ é ¼ Ac V0 Ai t́́ ½́́ Ấ" coord
  print "metrics " weight
  for g in run.glyphs { print " " g.id "," g.cluster "," g.advance "," g.dx "," g.dy }
  print "\n"
  points weight coord 65
  points weight coord 79
  points weight coord 233
  points weight coord 188
  points weight coord 120
  points weight coord 769
  var words = arr std.outline.MAX_ROWS_BYTES byte
  for id in 0..std.text.inter.GLYPHS {
    var path = try std.text.truetype.path std.text.fontbytes std.text.face id coord
    if path.curves.len > 0 then { let p = try std.outline.prepare path words 0 }
  }
}

fn points weight int, coord int, cp u32 = {
  let id = try std.text.truetype.glyph std.text.fontbytes std.text.face cp
  var vs = std.text.truetype.Vertices { }
  assert std.text.truetype.flatten std.text.fontbytes std.text.face id coord vs
  print "points " weight " " id
  for v in vs.points { print " " (trunc (float v.p.x * 1024.0)) "," (trunc (float v.p.y * 1024.0)) }
  print "\n"
}

-- A present but truncated variation table is a failed outline read.
fn invalid = {
  std.text.fontinit ()
  var face = std.text.face
  face.variations.len = 8
  if let path = std.text.truetype.path std.text.fontbytes face 1 std.text.variation.ONE then panic "weight: accepted a truncated gvar header"
}
