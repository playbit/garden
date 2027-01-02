-- The kit's text: Inter Variable at EM units, the default size,
-- shaped here and sent as glyph runs. Shaping stays in font units
-- through wrapping. Only the scene boundary quantizes to 26.6.
const EM f32 = 13.75

-- EM in 64ths of a unit, which fixed and the wrap count in.
const SIZE64 int = 880

-- A line's height unless the text says its own, and how far under a
-- line's middle its baseline is: half of what Inter's ascent has over
-- its descent at EM, 5.002 units.
const LINE int = 16

const RISE int = 5

-- The design's weights: MEDIUM for text and SEMIBOLD for a title.
const MEDIUM int = 500

const SEMIBOLD int = 600

fn fixed v int -> int = scaled SIZE64 v
fn size i int -> int = if els[i].em64 == 0 then SIZE64 else els[i].em64
fn scaled em int, v int -> int = (v * em + (if v < 0 then -std.text.face.units / 2 else std.text.face.units / 2)) / std.text.face.units
fn pixel v int -> int = (fixed v + 32) / 64

-- A width of font units in whole units, rounded up.
fn across v int -> int = (fixed v + 63) / 64

-- The face's coordinate for MEDIUM and for SEMIBOLD, each worked out
-- once (std.text.variation.coord).
global coords arr 2 int

global weighed bool

fn medium -> int = {
  weigh ()
  coords[0]
}

fn semibold -> int = {
  weigh ()
  coords[1]
}

fn weigh = {
  if weighed then return
  coords[0] = std.text.variation.coord MEDIUM
  coords[1] = std.text.variation.coord SEMIBOLD
  weighed = true
}

-- The end of the glyphs shown in a row and where the next row starts.
type WrappedRow = rec end int, next int

-- Runs are immutable and shared by all elements with the same bytes,
-- weight and spacing. A run keeps the breaks of the last width it was wrapped to.
type Cached = rec
  hash u32,
  chain int,
  stamp int,
  run std.text.Run,
  spacing int,
  width int,
  rowbase int,
  rows int

-- A description visits a line for each of its text elements at most, and
-- once more for the dots of one that is cut. So the lines are at most those
-- of the last description and of this one, and the unused ones (STALE).
const VISITS int = 2 * ELEMENTS

const LINES int = STALE + 2 * VISITS

-- The hash buckets hold a line slot plus one; zero ends a chain.
global buckets arr ELEMENTS int

global generation int
global lines buffer Cached
global visits buffer VISITS u32

-- Where a kept block's slots from the last description are after begin
-- collects unused lines. Empty when every slot is still where it was.
global moved buffer LINES int

-- Keep inactive lines until collecting them pays for copying the live
-- runs. Charge each line one plus its bytes and glyphs.
global charged int

global livecost int

-- Space for one row per glyph of a wrapped run. Changing widths reuses
-- that run’s range. Dead ranges leave with their run in begin.
global rowtable buffer WrappedRow

const STALE int = 16384

-- The bytes of text a description may say, about what a scene's 4,096
-- nodes of 21 glyphs can show: a shaped glyph is 64 bytes here, so
-- this is 4 MiB of lines at most. said is how many this description
-- has, and textcut whether a line of it was cut short for the rest.
const TEXTMAX int = 65536

global said int
global textcut bool

-- Each admitted node carries at most 256 bytes until reconciliation.
global placements arr 1048576 byte

global placed int
global shapes int
global fonts std.text.Fonts

fn begin = {
  trim moved
  if charged - livecost >= STALE then {
    for i in 0..buckets.len { buckets[i] = 0 }
    for _ in 0..lines.len { push moved (-1) }
    var live = buffer Cached
    var keptrows = buffer WrappedRow
    for j in 0..visits.len {
      let slot = int visits[j]
      moved[slot] = j
      let bucket = int (lines[slot].hash % u32 ELEMENTS)
      lines[slot].chain = buckets[bucket]
      buckets[bucket] = j + 1
      if lines[slot].rows > 0 then {
        let base = lines[slot].rowbase
        lines[slot].rowbase = keptrows.len
        for i in base..base + lines[slot].run.glyphs.len { push keptrows rowtable[i] }
      }
      push live lines[slot]
    }
    lines = live
    charged = livecost
    rowtable = keptrows
  }
  trim visits
  livecost = 0
  said = 0
  textcut = false
  generation = generation + 1
}

-- Count a shared line once among this description's live lines.
fn visit slot int = {
  if lines[slot].stamp == generation then return
  lines[slot].stamp = generation
  livecost = livecost + lines[slot].run.source.len + lines[slot].run.glyphs.len + 1
  push visits (u32 slot)
}

-- FNV-1a of the source bytes, mixed with the normalized font weight.
fn fingerprint s str, coord int -> u32 = {
  var h = u64 2166136261
  for b in s { h = (h ^ u64 b) * 16777619 & 0xFFFFFFFF }
  u32 ((h ^ u64 (coord + std.text.variation.ONE)) * 16777619 & 0xFFFFFFFF)
}

-- Check spacing and compare the bytes even on a hash collision.
fn lineof s str, coord int, spacing int, h u32 -> int = {
  var link = buckets[int (h % u32 ELEMENTS)]
  while link > 0 {
    let slot = link - 1
    let c = ref lines[slot]
    if c.hash == h && c.run.coord == coord && c.spacing == spacing && identical s c.run.source then return slot
    link = c.chain
  }
  -1
}

fn identical s str, t str -> bool = {
  if s.len != t.len then return false
  for j in 0..s.len { if s[j] != t[j] then return false }
  true
}

fn shaperun s str, coord int -> std.text.Run = std.text.fallback s coord (ref fonts)

-- A line of text s in ink at the weight coord: an element as wide as
-- the line, or, with a limit, limit where that is less, which wraps it;
-- its index, -1 when the description has no room. Equal text at the same
-- weight shares a run even when it moves to another element.
-- Past TEXTMAX bytes in the description the line is cut at a character.
fn line all str, ink u64, limit int, coord int -> int = spacedline all ink limit coord 0

-- Tracking in thousandths of an em. Shift whole shaped clusters so
-- marks stay with their base. There is no space after the last cluster.
fn spacedline all str, ink u64, limit int, coord int, spacing int -> int = {
  let i = add TextElement
  if i < 0 then return i
  var fits = min all.len (TEXTMAX - said)
  if fits < all.len then {
    textcut = true
    while fits > 0 && all[fits] & 0xC0 == 0x80 { fits = fits - 1 }
  }
  let s = all[0..fits]
  said = said + fits
  let slot = shared s coord spacing
  els[i].off = slot
  if limit != NOWRAP then {
    els[i].b.w = min limit (across lines[slot].run.advance)
    els[i].wrap = true
  }
  els[i].color = ink
  i
}

-- The slot of the line s, shaped unless it is known, which this
-- description uses.
fn shared s str, coord int, spacing int -> int = {
  let h = fingerprint s coord
  var slot = lineof s coord spacing h
  if slot < 0 then {
    slot = lines.len
    var run = shaperun s coord
    if spacing != 0 && run.glyphs.len > 1 then {
      var glyphs = copy run.glyphs
      let gap = (std.text.face.units * spacing + 500) / 1000
      var shift = 0
      for j in 1..glyphs.len {
        if glyphs[j].cluster != glyphs[j - 1].cluster then {
          glyphs[j - 1].advance = glyphs[j - 1].advance + gap
          shift = shift + gap
        }
        glyphs[j].pen = glyphs[j].pen + shift
      }
      run.glyphs = glyphs
      run.advance = run.advance + shift
    }
    let bucket = int (h % u32 ELEMENTS)
    push lines Cached { hash = h, chain = buckets[bucket], run = run, spacing = spacing }
    buckets[bucket] = slot + 1
    charged = charged + s.len + run.glyphs.len + 1
    shapes = shapes + 1
  }
  visit slot
  slot
}

-- How wide text element i is before it is laid out: what its box says,
-- else its line's own width.
fn wide i int -> int = if els[i].b.w > 0 then els[i].b.w else (scaled (size i) lines[els[i].off].run.advance + 63) / 64

-- Where the line that had slot off at the last description is now. A
-- line an element of that description had is one begin kept.
fn now off int -> int = if moved.len == 0 then off else moved[off]

-- How many bytes the line that had slot off at the last description
-- says: what keeping its element takes of the description's text.
fn keptbytes off int -> int = lines[now off].run.source.len

-- A kept block's text element i, put back as it was: its line, which it
-- knows by the slot it had at the last description, is one of this
-- description's too. The caller has seen that the description has room
-- for the block's text (keptbytes).
fn keep i int = {
  let slot = now els[i].off
  said = said + lines[slot].run.source.len
  visit slot
  els[i].off = slot
}

-- The lines of s, one under the other, each in ink at coord and wrapped
-- at limit: an empty one is a line's height of nothing.
fn paragraph s str, ink u64, limit int, coord int = {
  var start = 0
  loop {
    let end, next = std.text.line_break.paragraph s start
    if end == start then rect { h = LINE } else { line s[start..end] ink limit coord }
    if end == s.len then break
    start = next
  }
}

-- How wide s is as a line at the weight coord, in whole units.
fn width s str, coord int -> int = across (shaperun s coord).advance

-- Mark the byte boundaries of a paragraph once for its row walk.
fn breakmap s str -> buffer byte = {
  var marks = buffer byte
  for _ in 0..s.len + 1 { push marks 0 }
  std.text.linebreaks s marks
  marks
}

-- Glyph range first..end is shown, and next starts the following row.
-- Take the last legal break that fits both a shaping cluster and a
-- grapheme boundary. ASCII spaces may hang off the edge: a row with
-- spaces at its end stops before the first that does not fit, or before
-- the last when all fit, and the next row starts after them.
-- If an unbreakable run is wider than an empty row, split it at the
-- last cluster and grapheme boundary that fits, or show one whole.
fn wrap r ref std.text.Run, marks str, first int, width int -> int, int = {
  use std.text
  if first >= r.glyphs.len then return first, first
  let origin = r.glyphs[first].pen
  let room = width * 64 * text.face.units
  var last = -1
  var next = -1
  var over = -1
  var stop = r.glyphs[first].cluster
  var i = first
  while i < r.glyphs.len {
    let g = r.glyphs[i]
    var j = i + 1
    while j < r.glyphs.len {
      let offset = r.glyphs[j].cluster
      while stop < offset { stop = text.nextstop r.source stop }
      if offset != g.cluster && stop == offset then break
      j = j + 1
    }
    let edge = if j == r.glyphs.len then r.source.len else r.glyphs[j].cluster
    let mark = marks[edge]
    if mark == text.line_break.MUST then {
      let cp, _ = text.codepoint r.source g.cluster
      if text.line_break.hard cp then return (if over >= 0 then over else i), j
    }
    let right = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
    let fits = (right - origin) * SIZE64 <= room
    let space = i > first && edge == g.cluster + 1 && r.source[g.cluster] == 32
    if !fits && space && over < 0 then over = i
    if mark != 0 && (fits || space) then {
      last = if !space then j else if over >= 0 then over else i
      next = j
    }
    if !fits && (mark != 0 || !space) then {
      if last >= 0 then return last, next
      if i == first then return j, j
      if over >= 0 then return over, i
      return i, i
    }
    i = j
  }
  i, i
}

-- Measure and draw from the same row boundaries. A shared run can be
-- shown at several widths: each caller asks for its own before use.
fn rowsfor slot int, width int = {
  let c = ref lines[slot]
  if c.run.glyphs.len == 0 || c.rows > 0 && c.width == width then return
  let r = ref c.run
  let marks = breakmap r.source
  if c.rows == 0 then {
    c.rowbase = rowtable.len
    for _ in 0..r.glyphs.len { push rowtable WrappedRow { } }
  }
  c.rows = 0
  var first = 0
  while first < r.glyphs.len {
    let end, next = wrap r marks first width
    rowtable[c.rowbase + c.rows] = WrappedRow { end = end, next = next }
    c.rows = c.rows + 1
    first = next
  }
  c.width = width
}

fn height i int -> int = {
  let line = els[i].lineheight
  if !els[i].wrap then return line
  let slot = els[i].off
  rowsfor slot els[i].w
  line * max 1 lines[slot].rows
}

fn floor64 v int -> int = if v >= 0 then v / 64 else (v - 63) / 64

-- Keep the original line metrics. A packet clips its own ink, so it
-- must include both the shaped and the fully darkened outlines.
fn glyphbounds id int, coord int, dark int, font std.text.FontKind -> int, int, int, int = {
  use std.text
  if font == text.ColorEmoji then return -256, -832, 2752, 2048
  if font == text.Inter then return text.bounds id coord dark
  var l, t, r, b = text.cjk.bounds id coord
  var edge = coord
  while edge < dark {
    edge = if edge < 0 && dark > 0 then 0 else dark
    let x, y, u, v = text.cjk.bounds id edge
    l = min l x
    t = min t y
    r = max r u
    b = max b v
  }
  l, t, r, b
}

-- Glyphs start to end of run r as a glyph run's placements, written
-- at placed, which moves past them, each from the run's own bounds:
-- those bounds' left and top from the pen and the line's top, and
-- their width and height, in units, the line lineheight high.
fn bounded r ref std.text.Run, pen int, start int, end int, lineheight int -> int, int, int, int = boundsat r pen start end lineheight SIZE64

fn boundsat r ref std.text.Run, pen int, start int, end int, lineheight int, em int -> int, int, int, int = {
  use std.text
  let first = r.glyphs[start]
  let coord = if first.font == text.Cjk then text.cjk.coordinate r.coord else r.coord
  let dark = if first.font == text.ColorEmoji then coord else text.variation.darkened first.font coord 1
  let base = lineheight / 2 + (RISE * em + SIZE64 / 2) / SIZE64
  var left = scaled em (first.pen - pen)
  var right = scaled em (r.glyphs[end - 1].pen + r.glyphs[end - 1].advance - pen)
  var top = 0
  var bottom = lineheight * 64
  for j in start..end {
    let g = r.glyphs[j]
    let xmin, ymin, xmax, ymax = glyphbounds g.id coord dark first.font
    let origin = g.pen + g.dx - pen
    left = min left (scaled em (origin + xmin))
    right = max right (scaled em (origin + xmax))
    top = min top (base * 64 - scaled em (g.dy + ymax))
    bottom = max bottom (base * 64 - scaled em (g.dy + ymin))
  }
  let l = floor64 left
  let t = floor64 top
  for j in start..end {
    let g = r.glyphs[j]
    let p = scene.Placement { u32 g.id, i32 (scaled em (g.pen + g.dx - pen) - l * 64), i32 ((base - t) * 64 - scaled em g.dy) }
    store placements placed p
    placed = placed + scene.PLACEMENT
  }
  l, t, -floor64 (-right) - l, -floor64 (-bottom) - t
}

-- Each packet carries already placed glyph origins relative to its own
-- bounds. Keep the line's original pen even across packet boundaries.
-- After them it says the bytes of the line from glyph told's cluster to
-- glyph upto's, for the inspector's tree (std.scene.Node.saidsize):
-- what packetend gave it to say of its row. salt tells the packets of
-- one element's runs apart: its text's and the dots of a cut. Return
-- the first packet's id, the baseline origin they share when drawn.
fn packet i int, parent u32, x i32, y i32, r ref std.text.Run, pen int, start int, end int, salt int, told int, upto int, rowfirst u32 -> u32 = {
  use std.text
  let id = claim (mix els[i].key (u64 (salt + start))) els[i].key
  if id == 0 || nout == NODES then return rowfirst
  let row = if rowfirst == 0 then id else rowfirst
  let first = r.glyphs[start]
  let off = placed
  let l, t, w, h = boundsat r pen start end els[i].lineheight (size i)
  let shown = clusterat r told
  var said = clusterat r upto - shown
  if said < 0 || placed - off + said > scene.store.TEXT_MAX then said = 0
  for b in 0..said { placements[placed + b] = r.source[shown + b] }
  placed = placed + said
  let coord = if first.font == text.Cjk then text.cjk.coordinate r.coord else r.coord
  let resource = if first.font == text.ColorEmoji then text.noto.name () else if first.font == text.Cjk then text.cjk.name () else text.fontname
  var node = scene.Node { kind = scene.GlyphRun, parent = parent, rowfirst = row, x = f32 (x + i32 l), y = f32 (y + i32 t), w = f32 w, h = f32 h, em = f32 (size i) / 64.0, weight = (if first.font == text.ColorEmoji then 0 else u32 (coord + text.variation.ONE)), color = els[i].color, resource = resource, saidsize = u32 said }
  if els[i].lit && first.font != text.ColorEmoji then node = shimmered node
  if queue id node off (placed - off) then want i
  row
}

-- A cut line's nodes: the whole line, placed along the element's width
-- as it says, where it fits; else the glyphs that leave room for three
-- dots, and the dots after them.
fn emitcut i int, parent u32, x i32, y i32 = {
  let r = ref lines[els[i].off].run
  let em = size i
  let room = els[i].w * 64
  var n = r.glyphs.len
  var shift = 0
  var ending = -1
  var wider = 0
  if scaled em r.advance <= room then shift = (els[i].w - (scaled em r.advance + 63) / 64) * int (u32 els[i].b.along) / 2 else {
    ending = shared "..." r.coord 0
    wider = scaled em lines[ending].run.advance
    n = 0
    while n < r.glyphs.len {
      var next = n + 1
      while next < r.glyphs.len && r.glyphs[next].cluster == r.glyphs[n].cluster { next = next + 1 }
      let last = r.glyphs[next - 1]
      if scaled em (last.pen + last.advance) + wider > room then break
      n = next
    }
  }
  var j = 0
  var told = 0
  var rowfirst = u32 0
  while j < n {
    let last, upto = packetend r j n told
    rowfirst = packet i parent (x + i32 shift) y r 0 j last 16 told upto rowfirst
    j = last
    told = upto
  }
  if n == r.glyphs.len || wider > room then return
  let dots = ref lines[ending].run
  let end = if n == 0 then 0 else r.glyphs[n - 1].pen + r.glyphs[n - 1].advance
  let _ = packet i parent x y dots (-end) 0 dots.glyphs.len 8 0 dots.glyphs.len rowfirst
}

-- The byte of its line that glyph k's cluster starts at, and the
-- line's end for the glyph after the last.
fn clusterat r ref std.text.Run, k int -> int = if k < r.glyphs.len then r.glyphs[k].cluster else r.source.len

-- Where the packet that starts at glyph start of a row ends, before
-- end, and how far the row's text is said with it, which was said as
-- far as glyph told. A packet says as much of what its row has still
-- to say as fits beside one placement, whole clusters, and holds as
-- many placements of one face as fit beside that. So the first packet
-- of a row says the row, where that is 244 bytes or less, and the
-- inspector's tree has a line of the screen as a line of text; the
-- packets after it are placements alone. A longer row's next packets
-- say the rest of it, 244 bytes each at most. A cluster of more bytes
-- than that is said by none, nor is what its row has after it.
fn packetend r ref std.text.Run, start int, end int, told int -> int, int = {
  let base = clusterat r told
  var upto = told
  var k = told
  while k < end {
    k = k + 1
    while k < end && r.glyphs[k].cluster == r.glyphs[k - 1].cluster { k = k + 1 }
    let bytes = clusterat r k - base
    if bytes < 0 || bytes > scene.store.TEXT_MAX - scene.PLACEMENT then break
    upto = k
  }
  let most = (scene.store.TEXT_MAX - (clusterat r upto - base)) / scene.PLACEMENT
  var last = start + 1
  while last < end && last - start < most && r.glyphs[last].font == r.glyphs[start].font {
    last = last + 1
  }
  last, upto
}

-- The colour behind a field's selection, the program's to change, and a
-- secret's dots: how wide one is and how far apart they are, in units.
global selected u64 = 0x3C003B0039003500

const DOT int = 5
const DOTS int = 8
const STUB int = 4

-- Packet offsets and each source-only packet begin at a scalar boundary.
fn prefix s str, bytes int -> int = {
  var n = min bytes s.len
  while n > 0 && n < s.len && s[n] & 192 == 128 { n = n - 1 }
  n
}

-- An empty paragraph’s source packet names itself as the first of its row.
const EMPTY_ROW u32 = 0xFFFFFFFF

-- Source left after a full glyph packet, or bytes omitted at a break.
fn sources i int, parent u32, x i32, y i32, start int, source str, row u32 = {
  var pos = 0
  while pos < source.len {
    let size = prefix source[pos..source.len] scene.store.TEXT_MAX
    let key = mix (mix els[i].key 8) (u64 (start + pos))
    let id = claim key els[i].key
    if id == 0 || nout == NODES then return
    let off = placed
    for b in 0..size { placements[placed + b] = source[pos + b] }
    placed = placed + size
    let n = scene.Node { kind = scene.GlyphRun, parent = parent, rowfirst = (if row == EMPTY_ROW then id else row), x = f32 x, y = f32 y, h = f32 els[i].lineheight, em = EM, weight = u32 std.text.variation.ONE, resource = std.text.fontname, flags = scene.NODE_SELECTABLE, saidsize = u32 size }
    let _ = queue id n off size
    pos = pos + size
  }
}

-- One-byte cluster offsets follow the fixed placements. Keep source bytes
-- in drawing order even across changes of font, skipped spaces and long clusters.
fn indexedrow i int, parent u32, x i32, y i32, r ref std.text.Run, first int, end int, next int = {
  var row = u32 0
  var j = first
  if first == 0 then sources i parent x y 0 r.source[0..clusterat r first] 0
  while j < end {
    use std.text
    let base = clusterat r j
    let font = r.glyphs[j].font
    var k = j + 1
    while k < end && r.glyphs[k].font == font && (k - j + 1) * (scene.PLACEMENT + 1) + clusterat r k - base <= scene.store.TEXT_MAX {
      k = k + 1
    }
    let after = clusterat r k
    let size = prefix r.source[base..after] (scene.store.TEXT_MAX - (k - j) * (scene.PLACEMENT + 1))
    let id = claim (mix els[i].key (u64 (16 + j))) els[i].key
    if id == 0 || nout == NODES then return
    if row == 0 then row = id
    let off = placed
    let l, t, w, h = bounded r r.glyphs[first].pen j k els[i].lineheight
    for g in j..k { placements[placed + g - j] = byte (clusterat r g - base) }
    placed = placed + k - j
    for b in 0..size { placements[placed + b] = r.source[base + b] }
    placed = placed + size
    let coord = if font == text.Cjk then text.cjk.coordinate r.coord else r.coord
    let name = if font == text.Cjk then text.cjk.name () else if font == text.ColorEmoji then text.noto.name () else text.fontname
    var n = scene.Node { kind = scene.GlyphRun, parent = parent, rowfirst = row, x = f32 (x + i32 l), y = f32 (y + i32 t), w = f32 w, h = f32 h, em = EM, weight = (if font == text.ColorEmoji then 0 else u32 (coord + text.variation.ONE)), color = els[i].color, resource = name, flags = scene.NODE_SELECTABLE, saidsize = u32 size }
    if els[i].lit && font != text.ColorEmoji then n = shimmered n
    if queue id n off (placed - off) then want i
    sources i parent x y (base + size) r.source[base + size..after] row
    j = k
  }
  let hidden = clusterat r end
  sources i parent x y hidden r.source[hidden..clusterat r next] 0
}

fn emit i int, parent u32, x0 i32, y i32 = {
  if els[i].cut then {
    emitcut i parent x0 y
    return
  }
  let r = ref lines[els[i].off].run
  let me = els[i].key
  let high = els[i].lineheight
  let x = x0 - i32 els[i].shift
  if els[i].selw > 0 then {
    let n = scene.Node { kind = scene.Box, flags = scene.NODE_SELECTABLE, parent = parent, x = f32 (x + i32 els[i].selx), y = f32 y, w = f32 els[i].selw, h = f32 high, color = selected }
    let _ = queue (claim (mix me 2) me) n 0 0
  }
  let slot = els[i].off
  if els[i].wrap then rowsfor slot els[i].w
  var s = 0
  var row = 0
  while s < r.glyphs.len {
    var end = r.glyphs.len
    var next = end
    if els[i].wrap then {
      let bounds = rowtable[lines[slot].rowbase + row]
      end = bounds.end
      next = bounds.next
    }
    if els[i].indexed then indexedrow i parent x (y + i32 (high * row)) r s end next else {
      var j = s
      var told = s
      var rowfirst = u32 0
      while j < end {
        let last, upto = packetend r j end told
        rowfirst = packet i parent x (y + i32 (high * row)) r r.glyphs[s].pen j last 16 told upto rowfirst
        j = last
        told = upto
      }
    }
    row = row + 1
    s = next
  }
  if els[i].indexed && r.glyphs.len == 0 then sources i parent x y 0 r.source 0
  if els[i].indexed && els[i].ending != 0 then {
    let n = int (els[i].ending >> 24)
    var ending = arr 3 byte
    for b in 0..n { ending[b] = byte (els[i].ending >> u32 (b * 8) & 255) }
    sources i parent x (y + i32 (high * max 0 (row - 1))) r.source.len ending[0..n] (if r.glyphs.len == 0 then EMPTY_ROW else 0)
  }
  if els[i].dots > 0 then {
    let p = els[i].parent
    let first = max 0 (els[i].shift / DOTS)
    let last = min els[i].dots ((els[i].shift + els[p].w) / DOTS + 1)
    for d in first..last {
      let n = scene.Node { kind = scene.Box, parent = parent, x = f32 (x + i32 (d * DOTS + (DOTS - DOT) / 2)), y = f32 (y + i32 ((high - DOT) / 2)), w = f32 DOT, h = f32 DOT, radii = scene.round 2.5, color = els[i].color }
      let _ = queue (claim (mix me (u64 (32 + d))) me) n 0 0
    }
  }
  if els[i].markw > 0 then {
    let n = scene.Node { kind = scene.Box, parent = parent, x = f32 (x + i32 els[i].markx), y = f32 (y + i32 high - 1), w = f32 els[i].markw, h = 1, color = els[i].color }
    let _ = queue (claim (mix me 4) me) n 0 0
  }
  if els[i].caretx > 0 then {
    let n = scene.Node { kind = scene.Box, parent = parent, x = f32 (x + i32 (els[i].caretx - 1)), y = f32 y, w = 1, h = f32 high, color = els[i].caretcolor }
    let _ = queue (claim (mix me 3) me) n 0 0
  }
}

-- ---- Fields ----

-- The x of position p on the row that text element i shows, which
-- starts at byte a of the text t of the field worked on, in units from
-- where the row starts.
fn xof t view byte, i int, a int, p int -> int = {
  if edit.ed.len == 0 then return 0
  if edit.ed.flags & FIELD_SECRET != 0 then return DOTS * edit.graphemes t a p
  pixel (std.text.caretx (ref lines[els[i].off].run) (p - a))
}

-- Row r of the field worked on (std.ui.edit.ed), whose text is t: its
-- line in color, the hint while the field is empty, or a secret's dots,
-- of which nothing is shaped or said; and when the field has the keys
-- (shown) the selection's part of the row, wider by a STUB where it
-- goes on past the row's line feed, or the caret on it, in color over
-- the hint too.
fn rowline t view byte, r int, color u64, hint str, hintcolor u64, coord int, shown bool = {
  let row = edit.rowat r
  let a = int row.start
  let b = int row.end
  let secret = edit.ed.flags & FIELD_SECRET != 0
  let i = if edit.ed.len == 0 then line hint hintcolor NOWRAP coord else if secret then line "" color NOWRAP coord else line t[a..b] color NOWRAP coord
  if i < 0 then return
  if secret && edit.ed.len > 0 then {
    els[i].dots = edit.graphemes t a b
    els[i].b.w = max 1 (els[i].dots * DOTS)
  }
  els[i].shift = (edit.ed.scrollx + 32) / 64
  if !shown then return
  if composition.owner != 0 && edit.ed.key == composition.preview.id then {
    let first, last, after = edit.rowrange t r composition.lo (composition.lo + composition.marked)
    if first < last || after then {
      els[i].markx = xof t i a first
      els[i].markw = max 1 (xof t i a last - els[i].markx + (if after then STUB else 0))
    }
  }
  if edit.headrow () == r then {
    composition.rowel = i
    composition.x = xof t i a edit.ed.head - els[i].shift
  }
  let lo, hi, past = edit.rowsel t r
  if hi > lo || past then {
    let x0 = xof t i a lo
    els[i].selx = x0
    els[i].selw = xof t i a hi + (if past then STUB else 0) - x0
  } else if edit.ed.anchor == edit.ed.head && edit.headrow () == r then {
    els[i].caretx = 1 + xof t i a edit.ed.head
    els[i].caretcolor = color
  }
}

-- point() takes a box-local x in 64ths and applies padding and scroll.
-- A single line's actual origin also includes its parent's alignment.
fn fieldpointx owner u64, multi bool, x f32 -> int = {
  if multi then return int x * 64
  let id = int (find (mix owner 1))
  if id == 0 then return int x * 64
  let group = int (find (mix owner 2))
  let offset = if group > 0 then sent[group].n.scrollx else f32 0
  return (int x - sent[id].fieldx + edit.ed.padx) * 64 - edit.ed.scrollx - int (offset * 64)
}

-- A field with key k, as std.ui.field is: f and its text t in a box as
-- boxstyle says, in color at the weight coord, hint in hintcolor while
-- it is empty. clip is what the program does at the clipboard's
-- chords, given which (std.ui.edit.COPY, CUT or PASTE), the key's
-- gesture, a ticket for the clipboard, and for a copy or a cut the
-- text selected: true when it took the text, and a cut then takes it
-- out of the field, so that a program with no clipboard loses nothing
-- at a cut. A paste's text is the program's to put in when the
-- clipboard answers (std.ui.paste). A secret is not copied or cut.
--
-- The press read by this description puts the caret, its second in a
-- row takes the word and its third all; the pointer moved with the
-- button held selects from there. The field pressed has the keys, or
-- the one std.ui.grab gave them. Tab gives them to the field described
-- next, the first after the last, and Shift-Tab to the one before;
-- Escape lets them go. A field without the keys shows no caret and no
-- selection: when a field takes them from another, the window is
-- described again, the other having been described with them.
--
-- A field of one line scrolls left and right to keep its caret in the
-- room the layout last gave it, at each description while it has the
-- keys or is scrolled: a caret or a text its program wrote is brought
-- into view as one the keys moved is. A field of many lines is a list
-- of its rows (std.ui.list), which the scene scrolls and which
-- describes the rows in view; a caret that moved is brought into view.
-- Its rows are laid out for the room the layout last gave it, and it
-- is as high as the keys of this description left its rows. A
-- description whose layout gives a field of many lines, or a line that
-- has the keys or is scrolled, another room than it was described
-- with is run again. If the wrapped rows change its height, a third
-- pass fills the new viewport (std.ui.describe). Of eight such fields in a
-- description, a ninth having no room known. A line whose box hugs
-- its text has another room at each key that makes the text wider or
-- narrower, so it is run twice at each. A kept block
-- (std.ui.memo) with a field of many lines in it is described at
-- every description, the field's room being known only after it.
-- Before layout gives a large field its first width, these rows
-- are unwrapped paragraphs. A field that hugs its width uses their
-- glyphs for its intrinsic width. Other fields need only their boxes.
-- A hugged field takes its rows' height, up to its own maximum.
-- Measure toward that maximum: measuring a new paragraph can grow
-- the field and put the next paragraph in view in this same frame.
fn field k int, f ref Field, t view byte, boxstyle Box, color u64, hint str, hintcolor u64, coord int, clip (fn int, u32, str -> bool) -> bool = {
  let multi = f.flags & FIELD_MULTI != 0
  var bb = boxstyle
  bb.clip = true
  if multi then bb.row = false
  let p = pressed k bb
  var viewheight = winh
  var oldoff = 0
  if multi && sunk == 0 then {
    let measured = edit.wanted f.id
    let g = int (find (mix (mix els[current].key (u64 1 ^ 0x8000000000000000)) 2))
    if g != 0 && sent[g].shown then {
      oldoff = int (-sent[g].n.scrolly)
      viewheight = int sent[g].n.h
    }
    if measured.id != 0 then viewheight = measured.height
  }
  edit.bindat f t coord oldoff
  if sunk > 0 then {
    edit.unbind f
    leave ()
    return false
  }
  let me = current
  let owner = els[me].key
  if composition.owner == f.id then {
    if f.flags & FIELD_SECRET != 0 then composition.cancel () else if composition.sourceversion != f.version then composition.apply f t composition.lastmark
  }
  els[me].drags = true
  edit.ed.padx = padw me
  edit.ed.pady = padh me
  if multi then {
    let cache = ref edit.laid[edit.ed.slot]
    if cache.shiftframe != edit.frameid then {
      cache.shiftframe = edit.frameid
      cache.shift = 0
    }
    if bb.h == HUG && edit.ed.room > 0 then {
      let padding = 2 * padh me
      viewheight = max 0 (bound (edit.ROWS * LINE + padding) bb.minh bb.maxh - padding)
    }
    edit.ed.scrolly = edit.viewport t (max 0 (oldoff + cache.shift)) viewheight
    if memoat >= 0 then memohot = true
  }
  if grabbing || p.held || p.clicked then {
    if focus != 0 && focus != owner then again ()
    focus = owner
    grabbing = false
  }
  if pressin.owner == owner && composition.owner == f.id then {
    composition.bind f coord oldoff viewheight
    edit.press composition.bytes (fieldpointx owner multi pressin.x) (int pressin.y) pressin.clicks
    f.anchor = composition.source edit.ed.anchor
    f.caret = composition.source edit.ed.head
    f.upstream = edit.ed.upstream
    edit.drag0 = composition.source edit.drag0
    edit.drag1 = composition.source edit.drag1
    edit.dragof = f.id
    edit.dragversion = f.version
    edit.unbind (ref composition.preview)
    composition.cancel ()
    edit.bindat f t coord oldoff
    edit.ed.padx = padw me
    edit.ed.pady = padh me
    if multi then edit.ed.scrolly = edit.viewport t oldoff viewheight
    pressin.owner = 0
  }
  if pressin.owner == owner then {
    edit.press t (fieldpointx owner multi pressin.x) (int pressin.y) pressin.clicks
    pressin.owner = 0
  }
  if dragin.owner == owner then {
    edit.drag t (fieldpointx owner multi dragin.x) (int dragin.y)
    dragin.owner = 0
  }
  if edit.dragging != 0 && edit.dragof == f.id && held != owner then edit.release ()
  var submitted = false
  if focus == owner then {
    fieldkeyed = true
    if let m = composition.pending then {
      composition.apply f t m
      composition.pending = None
    }
    var q = 0
    var read = true
    while q < keyn {
      let event = keyevents[q]
      let code = event.logical
      let mods = event.modifiers
      q = q + 1
      if composition.owner == f.id then {
        if code == KEY_ESC && mods == 0 then {
          composition.cancel ()
          continue
        }
        if event.textsize == 0 && code >= scene.KEY_NAMED && code != edit.KEY_TAB then continue
        composition.cancel ()
      }
      if code == KEY_ESC && mods == 0 then {
        used q
        letgo ()
        if keyn > 0 then again ()
        read = false
        break
      }
      if code == edit.KEY_TAB && mods & (0xFFFFFFFF ^ scene.MOD_SHIFT) == 0 then {
        used q
        focus = 0
        if mods == 0 then grabbing = true else if fieldbefore != 0 then focus = fieldbefore else tolast = true
        again ()
        read = false
        break
      }
      let what = edit.key t code mods event.text[0..int event.textsize] event.time
      if what == edit.SUBMIT then {
        used q
        waiting = keyn > 0
        submitted = true
        read = false
        break
      }
      if what == edit.COPY || what == edit.CUT then {
        let took = clip what event.gesture t[min edit.ed.anchor edit.ed.head..max edit.ed.anchor edit.ed.head]
        if took && what == edit.CUT then { let _ = edit.delete t edit.ed.head event.time }
      } else if what == edit.PASTE then {
        let _ = clip what event.gesture ""
      }
    }
    if read then used keyn
  } else {
    edit.ed.anchor = edit.ed.head
    if edit.typingin f.id then edit.settle ()
  }
  let shown = focus == owner
  if !shown && composition.owner == f.id then composition.cancel ()
  let marked = shown && composition.owner == f.id
  if marked then {
    composition.bind f coord oldoff viewheight
    edit.reveal composition.bytes
    fieldrows composition.bytes me owner f coord bb color hint hintcolor multi shown oldoff viewheight
    edit.unbind (ref composition.preview)
  } else {
    fieldrows t me owner f coord bb color hint hintcolor multi shown oldoff viewheight
    edit.unbind f
  }
  fieldbefore = owner
  leave ()
  submitted
}

-- Describe the bound field. During composition t indexes the marked display.
fn fieldrows t view byte, me int, owner u64, f ref Field, coord int, bb Box, color u64, hint str, hintcolor u64, multi bool, shown bool, oldoff int, viewheight int = {
  if shown then {
    composition.fieldowner = owner
    composition.fieldel = me
    composition.rowel = -1
    composition.fieldid = f.id
    composition.fieldkind = if f.flags & FIELD_SECRET != 0 then scene.SecretInput else if multi then scene.MultiInput else scene.TextInput
    composition.x = edit.ed.padx
    composition.y = edit.ed.pady + edit.headrow () * LINE - edit.ed.scrolly
  }
  if !multi && (shown || edit.ed.scrollx > 0) then edit.reveal t
  if shown && bb.keyed != 0 then els[me].b.color = bb.keyed
  let measurebox = (multi || shown || edit.ed.scrollx > 0) && nwraps < wraps.len
  if measurebox then {
    wraps[nwraps] = me
    wrapids[nwraps] = f.id
    nwraps = nwraps + 1
  }
  if multi && bb.h == HUG then els[me].b.h = edit.ed.rows * LINE + 2 * (bb.pad + bb.pady)
  if multi then {
    if edit.ed.moved then {
      edit.headready t
      let offset = toshow (edit.headrow ()) LINE 0 edit.ed.scrolly viewheight
      let exact = edit.viewport t offset viewheight
      edit.ed.scrolly = edit.ed.scrolly + exact - offset
      rowto (edit.headrow ())
    }
    rowview = viewheight
    rowshift = edit.ed.scrolly - oldoff
    edit.laid[edit.ed.slot].shift = rowshift
    let high = LINE
    list 1 { w = FILL, h = FILL } edit.ed.rows high { r =>
      box { } {
        if !measurebox || bb.w == HUG || edit.ed.room > 0 || edit.ed.len <= edit.SLICE then rowline t r color hint hintcolor coord shown
      }
    }
  } else rowline t 0 color hint hintcolor coord shown
}
