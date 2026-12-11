-- A fixed-cell face in a horizontal RGBA8 atlas. IDs are local to the face.
-- Coordinates grow downwards. A wire face can use cellh for its baseline
-- because scene nodes specify the top of the cell.
type Face = rec
  cellw int,
  cellh int,
  baseline int,
  first u32,
  count u32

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
  var cp = match n {
    1 => u32 c
    2 => u32 (c & 0x1F)
    3 => u32 (c & 0x0F)
    _ => u32 (c & 0x07)
  }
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

type FontKind = enum#byte Inter#0 | ColorEmoji#1 | Cjk#2

-- Positioned in font units (1/2048 em for the bundled default instance).
-- dy is positive upwards, as in OpenType. Pen and advances stay fractional
-- in scene units until rasterization. Clusters index the original UTF-8.
type Positioned = rec
  id int,
  font FontKind,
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

global fontname arr 32 byte
global face truetype.Face
global definitions truetype.Span
global substitutions truetype.Span
global positioning truetype.Span
global subplan substitute.Plan
global posplan opentype.Plan

fn fontinit = {
  if face.units != 0 then return
  fontname = sha256 inter.FONT
  face = try truetype.open inter.FONT
  assert face.glyphs == inter.GLYPHS
  variation.interaxis = try variation.open inter.FONT
  definitions = try truetype.table inter.FONT 0x47444546
  substitutions = try truetype.table inter.FONT 0x47535542
  positioning = try truetype.table inter.FONT 0x47504F53
  var sub = arr 4 int
  sub[0] = 0x63636D70
  sub[1] = 0x6C6F636C
  sub[2] = 0x63616C74
  sub[3] = 0x6C696761
  var pos = arr 3 int
  pos[0] = 0x6B65726E
  pos[1] = 0x6D61726B
  pos[2] = 0x6D6B6D6B
  let gsub = inter.FONT[substitutions.off..substitutions.off + substitutions.len]
  substitute.prepare gsub (opentype.plan gsub 0x6C61746E 0x454E4720 sub) subplan
  posplan = opentype.plan inter.FONT[positioning.off..positioning.off + positioning.len] 0x6C61746E 0x454E4720 pos
}

-- Whether a Hangul jamo or syllable of class g joins the one of class
-- prev before it (UAX #29, GB6 to GB8).
fn hangul prev u32, g u32 -> bool = {
  prev == unicode.L && (g == unicode.L || g == unicode.V || g == unicode.LV || g == unicode.LVT) || (prev == unicode.LV || prev == unicode.V) && (g == unicode.V || g == unicode.T) || (prev == unicode.LVT || prev == unicode.T) && g == unicode.T
}

-- One extended grapheme, from a known boundary (Unicode 16, UAX #29).
fn nextstop s str, index int -> int = {
  if index >= s.len then return s.len
  let cp, first = codepoint s index
  let flags = unicode.properties cp
  var prev = unicode.grapheme cp flags
  var b = index + first
  if prev == unicode.CONTROL then return if cp == 13 && b < s.len && s[b] == 10 then b + 1 else b
  var pict = flags & unicode.PICTOGRAPH != 0
  var joined = false
  var indic = if flags >> 15 & 3 == 1 then 1 else 0
  var odd = prev == unicode.RI
  while b < s.len {
    let c, n = codepoint s b
    let f = unicode.properties c
    let g = unicode.grapheme c f
    let ic = f >> 15 & 3
    if g == unicode.CONTROL then break
    if !hangul prev g && g != unicode.EXTEND && g != unicode.ZWJ && g != unicode.SPACING && prev != unicode.PREPEND && !(indic == 2 && ic == 1) && !(joined && f & unicode.PICTOGRAPH != 0) && !(odd && g == unicode.RI) then break
    joined = pict && g == unicode.ZWJ
    pict = f & unicode.PICTOGRAPH != 0 || pict && g == unicode.EXTEND
    if ic == 1 then indic = 1 else if ic == 2 && indic != 0 then indic = 2 else if ic != 3 then indic = 0
    odd = g == unicode.RI && !odd
    prev = g
    b = b + n
  }
  b
}

-- Where the code point of s that ends at b starts, -1 where none ends
-- there: s is not UTF-8 before b.
fn pointbefore s str, b int -> int = {
  var k = b - 1
  while k > 0 && b - k < 4 && s[k] & 0xC0 == 0x80 { k = k - 1 }
  let cp, n = codepoint s k
  if cp == 0xFFFFFFFF || k + n != b then -1 else k
}

-- Whether a grapheme ends between the code point of s at d and the next
-- one, at b, whatever is before d: one of the two is a control, or no
-- rule joins the two and none that reads further back could. Those are
-- a pictograph after a joiner, a regional indicator after another, and
-- an Indic consonant after a linker or a mark of its conjunct: false
-- for them, though a grapheme may end there (nextstop).
fn settled s str, d int, b int -> bool = {
  let p, _ = codepoint s d
  let c, _ = codepoint s b
  let pf = unicode.properties p
  let f = unicode.properties c
  let prev = unicode.grapheme p pf
  let g = unicode.grapheme c f
  if prev == unicode.CONTROL || g == unicode.CONTROL then return p != 13 || c != 10
  if g == unicode.EXTEND || g == unicode.ZWJ || g == unicode.SPACING || prev == unicode.PREPEND then return false
  if prev == unicode.ZWJ && f & unicode.PICTOGRAPH != 0 || prev == unicode.RI && g == unicode.RI then return false
  let conjunct = pf >> 15 & 3
  if f >> 15 & 3 == 1 && (conjunct == 2 || conjunct == 3) then return false
  !hangul prev g
}

-- The grapheme's edge before index, and where the walk to it began:
-- the nearest edge before index that is one whatever is before it
-- (settled), looked for a code point at a time back from index, and
-- the text's start where there is none or the text is not UTF-8 on the
-- way. The graphemes from there are stepped over to the last before
-- index. In text of letters that is a code point or two; it is as far
-- as a grapheme is long, as a run of regional indicators is, which
-- pair from its start, and at the most the text.
fn prevstop s str, index int -> int, int = {
  if index <= 0 then return 0, 0
  var began = pointbefore s index
  while began > 0 {
    let d = pointbefore s began
    if d < 0 then {
      began = 0
      break
    }
    if settled s d began then break
    began = d
  }
  if began < 0 then began = 0
  var b = began
  while b < index {
    let next = nextstop s b
    if next >= index then return b, began
    b = next
  }
  b, began
}

fn shape s str, coord int -> Run = {
  assert coord >= -variation.ONE && coord <= variation.ONE
  fontinit ()
  var glyphs = buffer Positioned
  latin.nominal s glyphs
  let count = substitute.apply inter.FONT[substitutions.off..substitutions.off + substitutions.len] subplan.layout subplan.entries glyphs
  for i in 0..count {
    if glyphs[i].invisible == 0 then glyphs[i].advance = variation.advance inter.FONT face variation.interaxis glyphs[i].id coord
  }
  position.apply inter.FONT[definitions.off..definitions.off + definitions.len] inter.FONT[positioning.off..positioning.off + positioning.len] posplan glyphs[0..count] coord 1
  var pen = 0
  for i in 0..count {
    glyphs[i].pen = pen
    pen = pen + glyphs[i].advance
  }
  Run { s, glyphs[0..count], pen, coord }
}

-- The paragraph containing byte i, including its mandatory separator. A
-- caret at the end of a terminated paragraph is in the next paragraph.
fn paragraphstart s str, i int -> int = {
  var p = i
  while p > 0 {
    p = p - 1
    let n = linebreak.separator s p
    if n > 0 && p + n <= i then return p + n
  }
  0
}

fn paragraphspan s str, i int -> int, int = {
  let a = paragraphstart s i
  var b = i
  while b < s.len {
    let n = linebreak.separator s b
    if n > 0 then return a, b + n
    b = b + 1
  }
  a, b
}

-- Word navigation and pointer selection use the same grapheme classification.
fn wordy cp u32 -> bool = {
  if cp < 128 then return cp >= 48 && cp <= 57 || cp >= 65 && cp <= 90 || cp >= 97 && cp <= 122 || cp == 95
  if cp < 0xC0 || cp == 0xD7 || cp == 0xF7 then return false
  if cp >= 0x2000 && cp <= 0x206F || cp >= 0x3000 && cp <= 0x303F || cp == 0xFEFF then return false
  unicode.properties cp & unicode.PICTOGRAPH == 0
}

fn inword t str, i int, before int -> bool = {
  if i < 0 || i >= t.len then return false
  let cp, n = codepoint t i
  if wordy cp then return true
  if cp != 39 && cp != 46 && cp != 0x2019 then return false
  if i == 0 || i + n >= t.len || before == -1 then return false
  let after, _ = codepoint t (i + n)
  var b = before
  if b < 0 then {
    let prev, _ = prevstop t i
    b = prev
  }
  let last, _ = codepoint t b
  wordy after && wordy last
}

-- Scan forward once so long runs of regional indicators stay linear.
fn lastword t str, p0 int, stop int, on bool, multi bool -> int, int = {
  var q = p0
  var before = -1
  var was = false
  var start = -1
  while q < t.len && (q < stop || on && was) {
    let next = nextstop t q
    let hard = if multi then linebreak.separator t q != 0 else t[q] == 10
    let w = !hard && inword t q before
    if on && q < stop && next >= stop && !w then return q, next
    if hard then break
    if w && !was && q < stop then start = q
    was = w
    if q >= stop && !w then return start, q
    before = q
    q = next
  }
  start, q
}

-- Field hits are grapheme edges. A scene packet may point inside a
-- cluster, so accept a local non-word hit only at a known boundary.
fn wordspan s str, i int -> int, int = {
  if i == s.len then return i, i
  if !inword s i (-2) then {
    if i == 0 then return i, nextstop s i
    let prev = pointbefore s i
    if prev >= 0 && settled s prev i then return i, nextstop s i
  }
  let a, b = lastword s (paragraphstart s i) (i + 1) true true
  a, b
}

-- Keep the entire initially pressed unit selected when a drag crosses
-- back over it, including when the hit is a caret on its near edge.
fn dragrange first int, end int, lo int, hi int -> int, int = {
  if lo < first then return end, lo
  first, if hi > end then hi else end
}

-- A chain is walked for an extended grapheme. An explicit emoji presentation
-- and an emoji ligature request the color glyph when that face has it.
type Fonts = rec order buffer 3 FontKind, color noto.Face

fn intercovers s str -> bool = {
  let cp, n = codepoint s 0
  if n == s.len && try truetype.glyph inter.FONT face (latin.alias cp) != 0 then return true
  var glyphs = buffer Positioned
  latin.nominal s (ref glyphs)
  for g in glyphs { if g.invisible == 0 && g.id == 0 then return false }
  true
}

fn choose fonts ref Fonts, s str -> FontKind, int = {
  if fonts.order[0] == Inter && s.len == 1 && s[0] < 128 then return Inter, 0
  var color = 0
  if noto.candidate s then {
    for kind in fonts.order {
      if kind != ColorEmoji then continue
      let bytes = noto.FONT
      if bytes.len > 0 then {
        if fonts.color.cmap.len == 0 then fonts.color = noto.open bytes
        color = noto.glyph fonts.color bytes s
      }
      break
    }
  }
  for kind in fonts.order {
    if kind == Inter && color == 0 && intercovers s then return Inter, 0
    if kind == ColorEmoji && color != 0 then return ColorEmoji, color
    if kind == Cjk && cjk.ready () && cjk.covers (cjk.bytes ()) cjk.family.tt s then return Cjk, 0
  }
  Inter, 0
}

fn fallback s str, coord int, fonts ref Fonts -> Run = {
  fontinit ()
  if fonts.order.len == 0 then {
    push fonts.order Inter
    push fonts.order ColorEmoji
    push fonts.order Cjk
  }
  var ascii = true
  for b in s {
    if b >= 128 then {
      ascii = false
      break
    }
  }
  if ascii && fonts.order[0] == Inter then return shape s coord
  var glyphs = buffer Positioned
  var pen = 0
  var start = 0
  var b = 0
  var current = Inter
  var script = 0
  while b < s.len {
    let end = nextstop s b
    let kind, id = choose fonts s[b..end]
    var which = 0
    if kind == Cjk then {
      let scalar, _ = codepoint s b
      which = unicode.cjkscript scalar
    }
    if kind != current || kind == Cjk && script != 0 && which != 0 && which != script || kind == ColorEmoji then {
      if b > start then pen = appendrun current script s start b coord glyphs pen
      start = b
      current = kind
      script = which
    }
    if which != 0 then script = which
    if kind == ColorEmoji then {
      let advance = noto.ADVANCE * face.units / noto.UNITS
      push glyphs Positioned { id = id, font = kind, cluster = b, pen = pen, advance = advance }
      pen = pen + advance
      start = end
    }
    b = end
  }
  if start == 0 && current == Inter then return shape s coord
  if start < s.len then pen = appendrun current script s start s.len coord glyphs pen
  Run { s, glyphs[0..glyphs.len], pen, coord }
}

fn appendrun kind FontKind, script int, s str, start int, end int, coord int, out ref buffer Positioned, pen int -> int = {
  let r = if kind == Cjk then cjk.shape cjk.family (cjk.bytes ()) s[start..end] (variation.weight coord) script else shape s[start..end] coord
  for g in r.glyphs {
    var entry = g
    entry.cluster = g.cluster + start
    entry.pen = g.pen + pen
    push out entry
  }
  pen + r.advance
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
        let cp, _ = codepoint r.source b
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

-- The grapheme edge of run r nearest x, as a byte of its source: the
-- edges from the run's start, each at the x caretx gives it, until one
-- is past x. It is one walk of the run's glyphs and three of its text
-- however many graphemes a cluster holds: i..j are the glyphs of the
-- cluster the walk is in, whose stops are counted once, when an edge
-- first falls inside it, and seen..end is what of it the edges have
-- not come to, with before the stops they have passed.
fn hitbyte r ref Run, x int -> int = {
  var b = 0
  var left = caretx r 0
  var i = 0
  var j = 0
  var end = 0
  var stops = -1
  var seen = 0
  var before = 0
  while b < r.source.len {
    let next = nextstop r.source b
    var right = r.advance
    while i < r.glyphs.len {
      if j == i then {
        j = i + 1
        while j < r.glyphs.len && r.glyphs[j].cluster == r.glyphs[i].cluster { j = j + 1 }
        end = if j == r.glyphs.len then r.source.len else r.glyphs[j].cluster
        stops = -1
      }
      let g = r.glyphs[i]
      if next <= g.cluster then {
        right = g.pen
        break
      }
      if next < end then {
        if stops < 0 then {
          stops = 0
          seen = g.cluster
          while seen < end {
            let cp, _ = codepoint r.source seen
            seen = nextstop r.source seen
            if unicode.properties cp & unicode.IGNORABLE == 0 then stops = stops + 1
          }
          seen = g.cluster
          before = 0
        }
        while seen < end {
          let cp, _ = codepoint r.source seen
          let stop = nextstop r.source seen
          if stop > next then break
          if unicode.properties cp & unicode.IGNORABLE == 0 then before = before + 1
          seen = stop
        }
        let after = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
        right = if stops == 0 then g.pen else g.pen + (after - g.pen) * before / stops
        break
      }
      i = j
    }
    if 2 * x < left + right then return b
    left = right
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
  let i = int x
  if f32 i > x then i - 1 else i
}

fn vertexbounds vs ref truetype.Vertices, coord int -> GlyphBounds = {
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
  GlyphBounds { coord, floorunit lo.x, floorunit lo.y, -floorunit (-hi.x), -floorunit (-hi.y) }
}

fn bounds id int, coord int -> int, int, int, int = {
  if coord == 0 then return truetype.bounds inter.FONT face id
  let b = ref boundsbyid[id]
  if b.coord != coord then {
    var vs = truetype.Vertices { }
    assert truetype.flatten inter.FONT face id coord vs
    b = vertexbounds vs coord
  }
  b.xmin, b.ymin, b.xmax, b.ymax
}

-- Mark each byte before which a row may break: zero for prohibited, one
-- for an opportunity, linebreak.MUST for a forced break (including end).
fn linebreaks s str, marks view byte = {
  assert marks.len > s.len
  for i in 0..s.len { marks[i] = 0 }
  marks[s.len] = linebreak.MUST
  if s.len == 0 then return
  var reader = linebreak.Reader { head = linebreak.scalar s 0 }
  var history = linebreak.History { left = linebreak.Token { kind = linebreak.EDGE } }
  linebreak.pushleft (ref history) (linebreak.take s (ref reader))
  var cur = linebreak.take s (ref reader)
  var ahead = linebreak.take s (ref reader)
  var grapheme = 0
  while cur.kind != linebreak.EDGE {
    let next = linebreak.take s (ref reader)
    var mark = linebreak.boundary (ref history) cur ahead next.kind
    if mark != 0 && history.left.southeast && cur.southeast then {
      while grapheme < cur.start { grapheme = nextstop s grapheme }
      if grapheme != cur.start then mark = 0
    }
    marks[cur.start] = mark
    linebreak.pushleft (ref history) cur
    cur = ahead
    ahead = next
  }
}
