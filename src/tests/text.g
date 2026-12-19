-- Shaping and outline checks in a cell with only its boot console.
fn main = {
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
  collections ()
  var encoded = arr 4 byte
  encoded[0] = 0xC3
  encoded[1] = 0xA9
  encoded[2] = 0xFF
  encoded[3] = 0xC3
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
  for i in 0..9 {
    let cp, n = std.text.codepoint bad i
    assert cp == 0xFFFFFFFF && n == 1
  }
  bad[6] = 0x8F
  bad[7] = 0xBF
  bad[8] = 0xBF
  let highest, bytes = std.text.codepoint bad 5
  assert highest == 0x10FFFF && bytes == 4
  stops ()
  long ()
}

-- The reference coordinates come directly from Inter's default glyf table.
-- Change the first child of eacute to eacute, keeping the sfnt valid.
fn outlines = {
  use std.text.truetype std.text std.text.inter
  var font = arr inter.SIZE byte
  std.blit font inter.FONT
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
  std.blit font inter.FONT
  let directory = truetype.be font 4 2
  for i in 0..directory {
    if truetype.be font (12 + 16 * i) 4 == 0x676C7966 then font[20 + 16 * i] = 255
  }
  if let _ = truetype.open font then panic "text: accepted invalid table"
  std.blit font inter.FONT
  let last = 12 + 16 * (directory - 1)
  assert truetype.be font last 4 == 0x706F7374
  font[last + 8] = 255
  if let _ = truetype.open font then panic "text: accepted invalid unused table"
  print "text: composite, implied point, space, invalid offsets and component cycle passed\n"
}

-- Format 4 with two segments: U+0041..0042 use the two glyphIdArray
-- words (3, 4); U+FFFF is the sentinel. Moving the first entry up one
-- word leaves the first character in bounds but cuts off the second.
-- One format 12 group maps U+20000 and U+20001 to glyphs 3 and 4.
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
  var full = arr 40 byte
  full[3] = 1
  full[5] = 3
  full[7] = 10
  full[11] = 12
  full[13] = 12
  full[19] = 28
  full[27] = 1
  full[29] = 2
  full[33] = 2
  full[35] = 1
  full[39] = 3
  let large = try truetype.unicodecmap full { off = 0, len = full.len } 5
  let face12 = truetype.Face { cmap = large, glyphs = 5 }
  assert try truetype.glyph full face12 0x20001 == 4
  assert try truetype.glyph full face12 0x20002 == 0
  full[35] = 2
  if let _ = truetype.unicodecmap full { off = 0, len = full.len } 5 then panic "text: cmap group spans a missing glyph"
  table[41] = 2
  if let _ = truetype.cmap4 table cm then panic "text: cmap overlapped range offsets"
  table[41] = 6
  if let _ = truetype.cmap4 table cm then panic "text: truncated indirect cmap segment"
}

-- An ink-bearing path with all 256 segments and enough distinct crossings
-- to occupy the last legal singleton row. Check the collection height cap too.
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
  assert p.curves.len == 256 && rows == outline.MAX_ROWS && outline.shapecount data[0..size] == 1
  var desc = store.Resource { kind = u32 scene.OutlineResource, w = u32 outline.WIDTH, h = u32 rows, format = scene.FORMAT_RGBA8, size = u64 size }
  assert store.resourcecheck desc == scene.NoReason
  assert outline.shapecount data[0..size + 1024] == 0
  desc.h = u32 outline.COLLECTION_ROWS
  desc.size = u64 desc.h * 1024
  assert store.resourcecheck desc == scene.NoReason
  desc.h = desc.h + 1
  desc.size = desc.size + u64 (outline.WIDTH * 4)
  assert store.resourcecheck desc == scene.BadKind
  print "text: maximal outline " prepared.end " words, " rows " rows admitted in a singleton\n"
}

-- Two equal shapes make either side of their boundary a plausible
-- address. A list in a may not name a curve in b, even when aligned.
-- This row cannot fit a 257-word directory. The next valid prefix
-- is 19 << 9, a singleton with one curve and an empty first list.
fn collections = {
  use std.outline
  var p = outline.Path { }
  assert outline.move p outline.Point { 0, 0 }
  assert outline.line p outline.Point { 4, 0 }
  assert outline.line p outline.Point { 4, 4 }
  assert outline.close p
  var data = arr 1024 byte
  let single = try outline.prepare p data 0
  data[1023] = 1
  assert outline.shapecount data == 1
  data[1023] = 0
  let framed = try outline.prepare p data 2
  store data 0 (u32 2)
  store data 4 (u32 framed.end)
  assert framed.end == single.end + 2 && outline.shapecount data == 0
  let a = try outline.prepare p data 3
  let b = try outline.prepare p data a.end
  store data 0 (u32 3)
  store data 4 (u32 a.end)
  store data 8 (u32 b.end)
  assert outline.shapecount data == 2
  assert outline.shapecount data[0..1023] == 0
  for n in 0..3 {
    store data 0 (u32 n)
    assert outline.shapecount data == 0
  }
  for n in 257..9728 {
    store data 0 (u32 n)
    assert outline.shapecount data == 0
  }
  store data 0 (u32 3)
  for end in a.end - 1..a.end + 2 {
    store data 4 (u32 end)
    assert outline.shapecount data == (if end == a.end then u32 2 else u32 0)
  }
  store data 4 (u32 a.end)
  store data 8 (u32 a.end)
  assert outline.shapecount data == 0
  store data 8 (u32 0xFFFFFFFF)
  assert outline.shapecount data == 0
  store data 8 (u32 b.end)
  data[1023] = 1
  assert outline.shapecount data == 0
  data[1023] = 0
  let first = a.first + int (load u32 data (4 * a.first) >> 9)
  let offset = b.first - a.first
  store data (4 * first) (u32 (16 + (offset + 2) / 3 * 3))
  assert outline.shapecount data == 0
  data = arr 1024 byte
  for band in 0..16 { store data (4 * band) (u32 19 << 9) }
  assert outline.shapecount data == 1
}

-- What stops's texts are made of, as hex with a space between: a
-- letter, one with an acute, an acute, a joiner, a face, a regional
-- indicator, a Devanagari consonant, its linker, a nukta and a vowel
-- sign, a sign that is prepended, three Hangul jamo and two syllables,
-- a line feed, a carriage return, a soft hyphen, and three bytes that
-- are not UTF-8 alone and may be with what follows.
const UNITS str = "61 C3A9 CC81 E2808D F09F9880 F09F87B8 E0A495 E0A58D E0A4BC E0A4BE D880 E18480 E185A1 E186A8 EAB080 EAB081 0A 0D C2AD FF 80 E2"

const KINDS int = 22

fn nib c byte -> int = if c >= 65 then int c - 55 else int c - 48

-- Unit pick of UNITS written at byte n of runs: where the next goes.
fn unit pick int, n int -> int = {
  var p = 0
  for _ in 0..pick {
    while UNITS[p] != 32 { p = p + 1 }
    p = p + 1
  }
  var end = n
  while p + 1 < UNITS.len && UNITS[p] != 32 {
    runs[end] = byte (nib UNITS[p] * 16 + nib UNITS[p + 1])
    end = end + 1
    p = p + 2
  }
  end
}

-- The grapheme's edge before each byte of runs[0..n], as prevstop
-- finds it from near that byte, is the one a walk from the text's
-- start finds: how many of them it began further back than the code
-- point before the byte.
fn stopped n int -> int = {
  var far = 0
  for index in 1..n + 1 {
    var want = 0
    while true {
      let next = std.text.nextstop runs[0..n] want
      if next >= index then break
      want = next
    }
    let got, began = std.text.prevstop runs[0..n] index
    assert got == want && began <= got
    if began < std.text.pointbefore runs[0..n] index then far = far + 1
  }
  far
}

-- The grapheme before a byte is looked for from near it, in every text
-- of one to three of UNITS, every text of four of the eight that join
-- (the letter and the acute to the nukta), and 3,000 of four to ten
-- taken as a fixed sequence has them, and is the one a walk from the
-- start finds; from the code point before in 60,000 bytes of letters,
-- and from the text's start where a grapheme or a run of regional
-- indicators is all of it.
fn stops = {
  var texts = 0
  var bytes = 0
  var far = 0
  for a in 0..KINDS {
    for b in 0..KINDS + 1 {
      for c in 0..KINDS + 1 {
        if b == KINDS && c != KINDS then continue
        var n = unit a 0
        if b < KINDS then n = unit b n
        if c < KINDS then n = unit c n
        far = far + stopped n
        texts = texts + 1
        bytes = bytes + n
      }
    }
  }
  for t in 0..4096 {
    var n = 0
    var rest = t
    for _ in 0..4 {
      n = unit (if rest % 8 == 0 then 0 else rest % 8 + 1) n
      rest = rest / 8
    }
    far = far + stopped n
    texts = texts + 1
    bytes = bytes + n
  }
  var seed = u64 20261208
  for _ in 0..3000 {
    seed = (seed * 48271 + 12345) % 2147483647
    var n = 0
    for _ in 0..4 + int (seed >> 4) % 7 {
      seed = (seed * 48271 + 12345) % 2147483647
      n = unit (int (seed >> 4) % KINDS) n
    }
    far = far + stopped n
    texts = texts + 1
    bytes = bytes + n
  }
  for i in 0..30000 { let _ = unit 1 (2 * i) }
  let letter, near = std.text.prevstop runs[0..60000] 30000
  assert letter == 29998 && near == 29998
  runs[0] = 97
  for i in 0..30000 { let _ = unit 2 (1 + 2 * i) }
  let marked, whole = std.text.prevstop runs[0..60001] 60001
  assert marked == 0 && whole == 0
  for i in 0..15000 { let _ = unit 5 (4 * i) }
  let pair, run = std.text.prevstop runs[0..60000] 60000
  assert pair == 59992 && run == 0
  print "text: the grapheme before each of " bytes " bytes of " texts " texts, found from near the byte, is the one a walk from the text's start finds, " far " of them from further back than a code point\n"
}

-- Byte i of long text kind: 0 a letter under acutes, 1 arrows, each a
-- ligature, 2 a letter under an acute and a dot below in turn, and 3 a
-- hyphen, soft hyphens and a greater-than sign, n bytes, a ligature
-- across what does not show.
fn longbyte kind int, i int, n int -> byte = {
  if kind == 1 then return if i % 2 == 0 then 45 else 62
  if kind == 3 then return if i == 0 then 45 else if i == n - 1 then 62 else if i % 2 == 1 then 0xC2 else 0xAD
  if i == 0 then return 97
  if i % 2 == 1 then return 0xCC
  if kind == 2 && i % 4 == 0 then 0xA3 else 0x81
}

-- The microseconds that the first n bytes of long text kind take to
-- shape, times times one after another, or, where hit is said, that
-- the byte under an x in the last quarter of its shaped width takes to
-- find as often.
fn longtime kind int, n int, times int, hit bool -> int = {
  for i in 0..n { runs[i] = longbyte kind i n }
  var t0 = cpuTicks ()
  var r = std.text.shape runs[0..n] 0
  var found = r.glyphs.len
  if hit then t0 = cpuTicks ()
  let more = if hit then times else times - 1
  for _ in 0..more {
    if hit then found = std.text.hitbyte r (r.advance * 3 / 4) else r = std.text.shape runs[0..n] 0
  }
  let us = (cpuTicks () - t0) * 1000000 / cpuHz ()
  assert found >= 0 && r.glyphs.len > 0
  us
}

-- The least time of long text kind at few bytes four times over, and
-- at many, four times few, once: two spans of one length where the
-- time is the text's length, timed in turn so that a host that takes
-- time from one takes as much from the other, and until the whole is
-- no more than one and a half times the four, eight times at most.
-- Where the time is the square of the length the whole is four times
-- the four, however often it is timed.
fn longpair kind int, few int, many int, hit bool -> int, int = {
  var four = 0
  var whole = 0
  for round in 0..8 {
    let a = longtime kind few 4 hit
    let b = longtime kind many 1 hit
    if round == 0 || a < four then four = a
    if round == 0 || b < whole then whole = b
    if 2 * whole <= 3 * four then break
  }
  four, whole
}

-- A long text is shaped, and the byte under a press on it found, in
-- the time of its length: it takes no more than one and a half times
-- what four texts of a quarter its length take, where the square of it
-- would take four times that. A letter under 32,767 marks took 7.7 s,
-- when each mark walked back to its letter, and under an acute and a
-- dot below in turn 1.9 s by that walk; as many arrows 1.5 s, when
-- each ligature moved every glyph after it; a run of marks ordered
-- whatever its length was 71 ms of the two marks in turn, a square
-- under a time of the text's length, which a quarter against the whole
-- shows, two and a third times the four, where a half did by little;
-- and a press on a ligature across 32,766 soft hyphens 43 s, when each
-- grapheme of a cluster walked the cluster: that one is held at 4 and
-- 16 KiB, where the longer took 2.7 s, and then timed once at its
-- longest, which is held to nothing.
fn long = {
  use std.text
  let marks0, marks = longpair 0 16383 65535 false
  var r = text.shape runs[0..65535] 0
  assert r.glyphs.len == 32767 && r.glyphs[32766].cluster == 0 && r.glyphs[32766].dy > r.glyphs[32765].dy && r.advance == r.glyphs[0].advance
  let arrows0, arrows = longpair 1 16382 65534 false
  r = text.shape runs[0..65534] 0
  assert r.glyphs.len == 32767 && r.glyphs[32766].cluster == 65532 && r.glyphs[1].id == r.glyphs[32766].id
  let pairs0, pairs = longpair 2 16381 65533 false
  let hit0, hit1 = longpair 3 4096 16384 true
  assert 2 * marks <= 3 * marks0 && 2 * arrows <= 3 * arrows0 && 2 * pairs <= 3 * pairs0 && 2 * hit1 <= 3 * hit0
  let hit = longtime 3 65534 1 true
  r = text.shape runs[0..65534] 0
  assert r.glyphs.len == 32767 && r.glyphs[32766].cluster == 0 && text.hitbyte r (r.advance * 3 / 4) == 65533 && text.hitbyte r (r.advance / 4) == 0
  print "text: 64 KiB of marks on a letter shaped in " (marks / 1000) " ms, of arrows in " (arrows / 1000) " ms and of two marks in turn in " (pairs / 1000) " ms, and a press on a ligature across 8,191 soft hyphens found in " hit1 " us, each in no more than one and a half times what four of a quarter its length take; a press on one across 32,766 found in " (hit / 1000) " ms\n"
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
