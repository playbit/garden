-- A fixed-cell face in a horizontal RGBA8 atlas. IDs are local to the face.
-- Coordinates grow downwards. A wire face can use cellh for its baseline
-- because scene nodes specify the top of the cell.
type Face = rec
  cellw int,
  cellh int,
  baseline int,
  first u32,
  count u32

fn bundled -> Face = Face { departure.CELLW, departure.CELLH, departure.BASELINE, 32, 95 }

type Glyph = rec
  id u32,
  x int,
  y int,
  offset int

type Line = rec
  count int,
  advance int,
  left int,
  top int,
  right int,
  bottom int

-- The code point at byte b of text, UTF-8, and how many bytes it
-- took; a byte that starts no sequence, or a sequence cut short, is one
-- byte of the glyph the font lacks.
fn codepoint text str, b int -> u32, int = {
  let size = text.len
  let c = text[b]
  let n = if c < 0x80 then 1 else if c & 0xE0 == 0xC0 then 2 else if c & 0xF0 == 0xE0 then 3 else if c & 0xF8 == 0xF0 then 4 else 0
  if n == 0 || b + n > size then return 0xFFFFFFFF, 1
  var cp = if n == 1 then u32 c else if n == 2 then u32 (c & 0x1F) else if n == 3 then u32 (c & 0x0F) else u32 (c & 0x07)
  for j in 1..n {
    let t = text[b + j]
    if t & 0xC0 != 0x80 then return 0xFFFFFFFF, 1
    cp = cp << 6 | u32 (t & 0x3F)
  }
  if n == 2 && cp < 0x80 || n == 3 && cp < 0x800 || n == 4 && cp < 0x10000 then return 0xFFFFFFFF, 1
  if cp >= 0xD800 && cp <= 0xDFFF || cp > 0x10FFFF then return 0xFFFFFFFF, 1
  cp, n
}

-- Position one glyph at the given pen and return the next byte offset.
fn place face Face, text str, offset int, pen int -> Glyph, int = {
  let cp, n = codepoint text offset
  let id = if cp >= face.first && cp - face.first < face.count then cp - face.first else face.count - 1
  Glyph { id, pen, -face.baseline, offset }, offset + n
}

-- Write the selected cell's alpha into caller storage, tightly packed rows.
fn mask face Face, atlas slice byte, id u32, out view byte = {
  assert id < face.count && out.len >= face.cellw * face.cellh
  for y in 0..face.cellh {
    let row = (y * int face.count + int id) * face.cellw
    for x in 0..face.cellw { out[y * face.cellw + x] = atlas[(row + x) * 4 + 3] }
  }
}

-- Place a line, with an output slot per source byte sufficient even for
-- malformed input. Ink bounds are half open, all zero for an inkless line.
fn layout face Face, atlas slice byte, text str, out view Glyph -> Line = {
  var line = Line { }
  var offset = 0
  var ink = false
  while offset < text.len {
    let glyph, next = place face text offset line.advance
    out[line.count] = glyph
    for y in 0..face.cellh {
      let row = (y * int face.count + int glyph.id) * face.cellw
      for x in 0..face.cellw {
        if atlas[4 * (row + x) + 3] != 0 then {
          let gx = glyph.x + x
          let gy = glyph.y + y
          if !ink || gx < line.left then line.left = gx
          if !ink || gy < line.top then line.top = gy
          if !ink || gx >= line.right then line.right = gx + 1
          if !ink || gy >= line.bottom then line.bottom = gy + 1
          ink = true
        }
      }
    }
    offset = next
    line.count = line.count + 1
    line.advance = line.advance + face.cellw
  }
  line
}

-- Positioned in font units (1/2048 em for the bundled default instance).
-- dy is positive upwards, as in OpenType. Pen and advances stay fractional
-- in scene units until rasterization. Clusters index the original UTF-8.
type Positioned = rec
  id int,
  cluster int,
  invisible u32,
  pen int,
  advance int,
  dx int,
  dy int

type Run = rec
  source str,
  glyphs slice Positioned,
  advance int,
  coord int

global fontbytes arr inter.SIZE byte
global fontname arr 32 byte
global face truetype.Face
global definitions truetype.Span
global substitutions truetype.Span
global positioning truetype.Span
global subplan substitute.Plan
global posplan opentype.Plan

fn fontinit = {
  if face.units != 0 then return
  inter.bytes fontbytes
  fontname = sha256 fontbytes
  face = try truetype.open fontbytes
  assert face.glyphs == inter.GLYPHS
  variation.init ()
  definitions = try truetype.table fontbytes 0x47444546
  substitutions = try truetype.table fontbytes 0x47535542
  positioning = try truetype.table fontbytes 0x47504F53
  var sub = arr 4 int
  sub[0] = 0x63636D70
  sub[1] = 0x6C6F636C
  sub[2] = 0x63616C74
  sub[3] = 0x6C696761
  var pos = arr 3 int
  pos[0] = 0x6B65726E
  pos[1] = 0x6D61726B
  pos[2] = 0x6D6B6D6B
  let gsub = fontbytes[substitutions.off..substitutions.off + substitutions.len]
  substitute.prepare gsub (opentype.plan gsub 0x454E4720 sub) subplan
  posplan = opentype.plan fontbytes[positioning.off..positioning.off + positioning.len] 0x454E4720 pos
}

-- UAX #29 GB3–GB5, GB9 and GB9a for Latin text. A missing glyph has
-- the same editing boundaries as a glyph the font can draw.
fn nextstop s str, index int -> int = {
  if index >= s.len then return s.len
  let cp, first = codepoint s index
  var b = index + first
  if cp == 13 && b < s.len && s[b] == 10 then return b + 1
  if unicode.properties cp & unicode.CONTROL != 0 then return b
  while b < s.len {
    let mark, n = codepoint s b
    if unicode.properties mark & unicode.EXTEND == 0 then break
    b = b + n
  }
  b
}

fn prevstop s str, index int -> int = {
  var b = 0
  while b < index {
    let next = nextstop s b
    if next >= index then return b
    b = next
  }
  b
}

fn shape s str, coord int -> Run = {
  assert coord >= -variation.ONE && coord <= variation.ONE
  fontinit ()
  var glyphs = buffer Positioned
  latin.nominal s glyphs
  let count = substitute.apply fontbytes[substitutions.off..substitutions.off + substitutions.len] subplan glyphs
  for i in 0..count {
    if glyphs[i].invisible == 0 then glyphs[i].advance = variation.advance glyphs[i].id coord
  }
  position.apply fontbytes[definitions.off..definitions.off + definitions.len] fontbytes[positioning.off..positioning.off + positioning.len] posplan glyphs[0..count] coord
  var pen = 0
  for i in 0..count {
    glyphs[i].pen = pen
    pen = pen + glyphs[i].advance
  }
  Run { s, glyphs[0..count], pen, coord }
}

-- Inter has no LigCaretList. Divide its advance between the graphemes
-- that contributed to a substitution. Attached marks share the base stop.
fn caretx r ref Run, index int -> int = {
  var i = 0
  while i < r.glyphs.len {
    let g = r.glyphs[i]
    var j = i + 1
    while j < r.glyphs.len && r.glyphs[j].cluster == g.cluster { j = j + 1 }
    let end = if j == r.glyphs.len then r.source.len else r.glyphs[j].cluster
    if index <= g.cluster then return g.pen
    if index < end then {
      var b = g.cluster
      var stops = 0
      var before = 0
      while b < end {
        let cp, n = codepoint r.source b
        b = nextstop r.source b
        if unicode.properties cp & unicode.IGNORABLE == 0 then {
          stops = stops + 1
          if b <= index then before = before + 1
        }
      }
      let right = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
      if stops == 0 then return g.pen
      return g.pen + (right - g.pen) * before / stops
    }
    i = j
  }
  r.advance
}

fn hitbyte r ref Run, x int -> int = {
  var b = 0
  while b < r.source.len {
    let next = nextstop r.source b
    if 2 * x < caretx r b + caretx r next then return b
    b = next
  }
  b
}

-- The glyf header gives default control bounds. Cache the varied control
-- bounds too, so an unchanged line can be repainted without flattening it.
type GlyphBounds = rec
  coord int,
  xmin int,
  ymin int,
  xmax int,
  ymax int

global boundsbyid arr inter.GLYPHS GlyphBounds

fn floorunit x f32 -> int = {
  let i = trunc (float x)
  if f32 i > x then i - 1 else i
}

fn bounds id int, coord int -> int, int, int, int = {
  if coord == 0 then return truetype.bounds fontbytes face id
  let b = ref boundsbyid[id]
  if b.coord != coord then {
    var vs = truetype.Vertices { }
    assert truetype.flatten fontbytes face id coord vs
    var lo = outline.Point { }
    var hi = outline.Point { }
    if vs.points.len > 0 then {
      lo = vs.points[0].p
      hi = lo
      for v in vs.points {
        lo = outline.Point { outline.low lo.x v.p.x, outline.low lo.y v.p.y }
        hi = outline.Point { outline.high hi.x v.p.x, outline.high hi.y v.p.y }
      }
    }
    b = GlyphBounds { coord, floorunit lo.x, floorunit lo.y, -floorunit (-hi.x), -floorunit (-hi.y) }
  }
  b.xmin, b.ymin, b.xmax, b.ymax
}
