-- The Japanese variable face. Table spans index the read-only mapping.
-- Each script builds its selected lookups the first time a run uses it.
type Font = rec
  tt truetype.Face,
  axis variation.Axis,
  defs truetype.Span,
  sub truetype.Span,
  pos truetype.Span,
  scripts arr 7 bool,
  subs arr 7 opentype.Plan,
  positions arr 7 opentype.Plan

global family Font

-- Scene resources use the SHA-256 of the exact font bytes.
fn name -> arr 32 byte = {
  var hash = arr 32 byte
  store hash 0 (u64 0x6E387BBF839B0C24)
  store hash 8 (u64 0x68E0E75A9939AEDB)
  store hash 16 (u64 0x4A2ED984F48345ED)
  store hash 24 (u64 0x1A7BF2B55841C374)
  hash
}

-- Verified range ID for Noto Sans CJK JP variable. See tools/ui-assets/Noto-CJK-LICENSE.txt.
const FONT str = blob "Bze3zDRqjwKtyMATJdw3cxJzf6HDQV8QPjNNvpozVWww"

fn bytes -> str = FONT

fn open bytes str -> opt Font = {
  let f = try truetype.open bytes
  let axis = try variation.open bytes
  let gd = try truetype.table bytes 0x47444546
  let gs = try truetype.table bytes 0x47535542
  let gp = try truetype.table bytes 0x47504F53
  Some Font { tt = f, axis = axis, defs = gd, sub = gs, pos = gp }
}

fn plans f ref Font, data str, script int = {
  if f.scripts[script] then return
  let tags = "DFLTlatngrekcyrlhanikanahang"
  let tag = opentype.longword tags (4 * script)
  let language = 0x4A414E20
  var sub = arr 4 int
  sub[0] = 0x63636D70
  sub[1] = 0x6C6F636C
  sub[2] = 0x63616C74
  sub[3] = 0x6C696761
  var pos = arr 3 int
  pos[0] = 0x6B65726E
  pos[1] = 0x6D61726B
  pos[2] = 0x6D6B6D6B
  f.subs[script] = opentype.plan data[f.sub.off..f.sub.off + f.sub.len] tag language sub
  f.positions[script] = opentype.plan data[f.pos.off..f.pos.off + f.pos.len] tag language pos
  f.scripts[script] = true
}

-- Scale signed font-unit coordinates to the line's common em.
fn units value int, em int -> int = (value * face.units + (if value < 0 then -em / 2 else em / 2)) / em

fn shape f ref Font, data str, s str, weight int, script int -> Run = {
  plans f data script
  let coord = variation.normalized data f.axis weight
  var glyphs = buffer Positioned
  var b = 0
  while b < s.len {
    let end = nextstop s b
    let _ = nominal data f.tt s[b..end] b glyphs
    b = end
  }
  let uncached = buffer int
  let count = substitute.apply data[f.sub.off..f.sub.off + f.sub.len] f.subs[script] uncached glyphs
  for i in 0..count {
    if glyphs[i].invisible == 0 then glyphs[i].advance = variation.advance data f.tt f.axis glyphs[i].id coord
  }
  position.apply data[f.defs.off..f.defs.off + f.defs.len] data[f.pos.off..f.pos.off + f.pos.len] f.positions[script] glyphs[0..count] coord
  var pen = 0
  for i in 0..count {
    glyphs[i].pen = pen
    glyphs[i].advance = units glyphs[i].advance f.tt.units
    glyphs[i].dx = units glyphs[i].dx f.tt.units
    glyphs[i].dy = units glyphs[i].dy f.tt.units
    pen = pen + glyphs[i].advance
  }
  Run { s, glyphs[0..count], pen, coord }
}

fn coordinate intercoord int -> int = variation.normalized (bytes ()) family.axis (variation.weight intercoord)

-- The painter substitutes glyph zero when a contour or band exceeds its
-- fixed bounds. Include that ink as well when computing the packet's clip.
fn bounds id int, coord int -> int, int, int, int = {
  var vs = truetype.Vertices { }
  var b = GlyphBounds { }
  if truetype.flatten (bytes ()) family.tt id coord vs then b = vertexbounds vs coord
  let l, t, r, bottom = truetype.bounds (bytes ()) family.tt 0
  let scale = f32 face.units / f32 family.tt.units
  let left = if b.xmin < l then b.xmin else l
  let top = if b.ymin < t then b.ymin else t
  let right = if b.xmax > r then b.xmax else r
  let bot = if b.ymax > bottom then b.ymax else bottom
  floorunit (f32 left * scale), floorunit (f32 top * scale), -floorunit (-f32 right * scale), -floorunit (-f32 bot * scale)
}

-- Open the outline tables in each cell on its first use of this face.
fn ready -> bool = {
  if family.tt.units != 0 then return true
  let data = bytes ()
  if data.len == 0 then return false
  if let f = open data then family = f
  family.tt.units != 0
}

fn packed d str, p int, size int -> int = {
  var result = 0
  for i in p..p + size { result = result * 64 + int d[i] - 48 }
  result
}

fn decompose cp u32, out ref buffer latin.Mark = {
  use unicode.data
  let d = data.DECOMPOSITIONS
  var lo = 0
  var hi = d.len / 8
  while lo < hi {
    let mid = (lo + hi) / 2
    let v = packed d (mid * 8) 4
    if int cp < v then hi = mid else if int cp > v then lo = mid + 1 else {
      let first = packed d (mid * 8 + 4) 3
      let count = int d[mid * 8 + 7] - 48
      for j in first..first + count { latin.append out (u32 (packed data.SPELLINGS (j * 4) 4)) }
      return
    }
  }
  latin.append out cp
}

fn compose a u32, b u32 -> u32 = {
  if a >= 0x1100 && a < 0x1113 && b >= 0x1161 && b < 0x1176 then return 0xAC00 + ((a - 0x1100) * 21 + b - 0x1161) * 28
  if a >= 0xAC00 && a < 0xD7A4 && (a - 0xAC00) % 28 == 0 && b > 0x11A7 && b < 0x11C3 then return a + b - 0x11A7
  let d = unicode.data.COMPOSITIONS
  var lo = 0
  var hi = d.len / 12
  while lo < hi {
    let mid = (lo + hi) / 2
    let first = u32 (packed d (mid * 12) 4)
    let second = u32 (packed d (mid * 12 + 4) 4)
    if a < first || a == first && b < second then hi = mid else if a != first || b != second then lo = mid + 1 else return u32 (packed d (mid * 12 + 8) 4)
  }
  0
}

-- The nominal glyphs of one grapheme. Try a mapped singleton directly.
-- Otherwise reorder its marks and compose only pairs the face can draw.
fn nominal data str, f truetype.Face, s str, start int, out ref buffer Positioned -> bool = {
  let scalar, size = codepoint s 0
  let first = try truetype.glyph data f scalar
  if size == s.len && first != 0 && unicode.properties scalar & unicode.IGNORABLE == 0 then {
    push out Positioned { font = Cjk, id = first, cluster = start }
    return true
  }
  var marks = buffer latin.Mark
  var b = 0
  while b < s.len {
    let cp, n = codepoint s b
    decompose cp marks
    b = b + n
  }
  latin.reorder marks
  var count = 0
  var starter = -1
  var previous = 0
  for i in 0..marks.len {
    let m = marks[i]
    if starter >= 0 && (previous == 0 || previous < m.order) then {
      let composed = compose marks[starter].cp m.cp
      if composed != 0 && try truetype.glyph data f composed != 0 then {
        marks[starter].cp = composed
        continue
      }
    }
    if m.order == 0 then starter = count
    marks[count] = m
    count = count + 1
    previous = m.order
  }
  var covered = true
  for i in 0..count {
    let cp = marks[i].cp
    let invisible = unicode.properties cp & unicode.IGNORABLE != 0
    let id = try truetype.glyph data f (if invisible then 32 else cp)
    if id == 0 && !invisible then covered = false
    push out Positioned { font = Cjk, id = id, cluster = start, invisible = (if invisible then cp else 0) }
  }
  covered
}

fn covers data str, f truetype.Face, s str -> bool = {
  var glyphs = buffer Positioned
  nominal data f s 0 glyphs
}
