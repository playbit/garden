-- The kit's text: Inter Variable at EM units, the design's one size,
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

fn fixed v int -> int = (v * SIZE64 + (if v < 0 then -std.text.face.units / 2 else std.text.face.units / 2)) / std.text.face.units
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

type Cached = rec
  key u64,
  stamp int,
  shaped int,
  run std.text.Run

-- The shaped lines of the last description and of this one: a line is
-- its element's, by its key, and shaped anew only when its text or its
-- weight is another. A line's stamp is the description that came to it
-- last, and shaped the one that shaped it anew in its slot last. visits are the lines of this description in the
-- order it came to them, which is the order begin leaves them in, so
-- that a description that says what the last one said finds each line
-- where it looks first.
global generation int

global lines buffer Cached
global visits buffer int

-- Where each line of the last description is now, by the slot it had
-- then: what begin did to lines, for a kept block's texts, which know
-- their lines by those slots (keep). Empty when begin left every line
-- where it was.
global moved buffer int

-- A line shaped anew in its slot leaves the glyphs it had behind in
-- lines' storage, which gives nothing back until lines is made anew
-- (docs/lang.md 3, "Data stacks"). stale is how many glyphs were so
-- left since then, and STALE how many begin lets there be: a megabyte
-- of them, 64 bytes a glyph. A label that changes under its key in a
-- description that is otherwise the last one's, a clock's or a field's,
-- would else grow its cell until it ends.
global stale int

const STALE int = 16384

-- Where lineof looks first: the line after the one it found last.
global nextline int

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
global emoji std.text.noto.Face

fn begin = {
  var same = visits.len == lines.len && stale < STALE
  for j in 0..visits.len { if visits[j] != j then same = false }
  trim moved
  if !same then {
    for _ in 0..lines.len { push moved (-1) }
    var live = buffer Cached
    for j in 0..visits.len {
      moved[visits[j]] = j
      push live lines[visits[j]]
    }
    lines = live
    stale = 0
  }
  trim visits
  nextline = 0
  said = 0
  textcut = false
  generation = generation + 1
}

-- Line slot is one of this description's.
fn visit slot int = {
  if lines[slot].stamp == generation then return
  lines[slot].stamp = generation
  push visits slot
}

-- The line of the element with key k, -1 for none: the one after the
-- line found last, which it is while a description says its texts in
-- the order the last one did, from wherever the two fell in step (a
-- list scrolled a row, a block that came or went); else wherever it is.
fn lineof k u64 -> int = {
  var slot = -1
  if nextline < lines.len && lines[nextline].key == k then slot = nextline else {
    for j in 0..lines.len {
      if lines[j].key == k then {
        slot = j
        break
      }
    }
  }
  if slot >= 0 then nextline = slot + 1
  slot
}

fn identical s str, t str -> bool = {
  if s.len != t.len then return false
  for j in 0..s.len { if s[j] != t[j] then return false }
  true
}

fn shaperun s str, coord int -> std.text.Run = if emoji.cmap.len > 0 then std.text.mixed s coord (ref emoji) else std.text.shape s coord

-- A line of text s in ink at the weight coord: an element as wide as
-- the line, or, with a limit, limit where that is less, which wraps it;
-- its index, -1 when the description has no room. Two elements of one
-- description that share a key and say the same share a line; two that
-- differ have a line each, which each finds again while the order holds.
-- Past TEXTMAX bytes in the description the line is cut at a character.
fn line all str, ink u64, limit int, coord int -> int = {
  let i = add TextElement
  if i < 0 then return i
  var fits = min all.len (TEXTMAX - said)
  if fits < all.len then {
    textcut = true
    while fits > 0 && all[fits] & 0xC0 == 0x80 { fits = fits - 1 }
  }
  let s = all[0..fits]
  said = said + fits
  let k = els[i].key
  var slot = lineof k
  if slot >= 0 && (lines[slot].run.coord != coord || !identical s lines[slot].run.source) then {
    if lines[slot].stamp == generation then slot = -1 else {
      stale = stale + lines[slot].run.glyphs.len + 1
      lines[slot].run = shaperun s coord
      lines[slot].shaped = generation
      shapes = shapes + 1
    }
  }
  if slot < 0 then {
    slot = lines.len
    let run = shaperun s coord
    push lines Cached { key = k, run = run }
    shapes = shapes + 1
  }
  visit slot
  els[i].off = slot
  if limit != NOWRAP then {
    els[i].b.w = min limit (across lines[slot].run.advance)
    els[i].wrap = true
  }
  els[i].color = ink
  i
}

-- How wide text element i is before it is laid out: what its box says,
-- else its line's own width.
fn wide i int -> int = if els[i].b.w > 0 then els[i].b.w else across lines[els[i].off].run.advance

-- Where the line that had slot off at the last description is now. A
-- line an element of that description had is one begin kept.
fn now off int -> int = if moved.len == 0 then off else moved[off]

-- Whether the line that had slot off at the last description says
-- something else in this one already: an element of the same key came
-- first and shaped it anew. One that came first and says the same
-- shares the line, which is then still the kept element's.
fn taken off int -> bool = lines[now off].shaped == generation

-- How many bytes the line that had slot off at the last description
-- says: what keeping its element takes of the description's text.
fn keptbytes off int -> int = lines[now off].run.source.len

-- A kept block's text element i, put back as it was: its line, which it
-- knows by the slot it had at the last description, is one of this
-- description's too. The caller has seen that the description has room
-- for the block's text (keptbytes) and that no element before the block
-- shaped the line anew (taken).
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
  for j in 0..s.len + 1 {
    if j == s.len || s[j] == 10 then {
      if j == start then rect Box { h = LINE } else { line s[start..j] ink limit coord }
      start = j + 1
    }
  }
}

-- How wide s is as a line at the weight coord, in whole units.
fn width s str, coord int -> int = across (shaperun s coord).advance

-- A row can break where both a shaping cluster and an editing grapheme
-- end. A ligature may span graphemes, or a base and its following
-- non-joiner may have distinct shaping clusters inside one grapheme.
fn wrap r ref std.text.Run, first int, width int -> int, int = {
  var space = -1
  var i = first
  if i >= r.glyphs.len then return i, i
  var stop = r.glyphs[first].cluster
  while i < r.glyphs.len {
    let g = r.glyphs[i]
    var j = i + 1
    while j < r.glyphs.len {
      let offset = r.glyphs[j].cluster
      while stop < offset { stop = std.text.nextstop r.source stop }
      if offset != g.cluster && stop == offset then break
      j = j + 1
    }
    let right = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
    if j == i + 1 && r.source[g.cluster] == 32 && i > first then space = i
    if (right - r.glyphs[first].pen) * SIZE64 > width * 64 * std.text.face.units then {
      if space >= 0 then return space, space + 1
      if i == first then return j, j
      return i, i
    }
    i = j
  }
  i, i
}

fn height i int -> int = {
  let line = els[i].lineheight
  if !els[i].wrap then return line
  let r = ref lines[els[i].off].run
  var s = 0
  var h = 0
  while s < r.glyphs.len {
    let _, next = wrap r s els[i].w
    h = h + line
    s = next
  }
  max line h
}

fn floor64 v int -> int = if v >= 0 then v / 64 else (v - 63) / 64

-- The union of the pinned COLRv1 clip boxes, in the line's Inter units.
fn glyphbounds id int, coord int, color bool -> int, int, int, int = {
  if color then return -256, -832, 2752, 2048
  std.text.bounds id coord
}

-- Each packet carries already placed glyph origins relative to its own
-- bounds. Keep the line's original pen even across packet boundaries.
-- After them it says the bytes of the line from glyph told's cluster to
-- glyph upto's, for the inspector's tree (cell/scene.h, said_size):
-- what packetend gave it to say of its row. salt tells the packets of
-- one element's runs apart: its text's and the dots of a cut.
fn packet i int, parent u32, x i32, y i32, r ref std.text.Run, pen int, start int, end int, salt int, told int, upto int = {
  let id = claim (mix els[i].key (u64 (salt + start))) els[i].key
  if id == 0 || nout == NODES then return
  let first = r.glyphs[start]
  let base = els[i].lineheight / 2 + RISE
  var left = fixed (first.pen - pen)
  var right = fixed (r.glyphs[end - 1].pen + r.glyphs[end - 1].advance - pen)
  var top = 0
  var bottom = els[i].lineheight * 64
  for j in start..end {
    let g = r.glyphs[j]
    let xmin, ymin, xmax, ymax = glyphbounds g.id r.coord first.emoji
    let origin = g.pen + g.dx - pen
    left = min left (fixed (origin + xmin))
    right = max right (fixed (origin + xmax))
    top = min top (base * 64 - fixed (g.dy + ymax))
    bottom = max bottom (base * 64 - fixed (g.dy + ymin))
  }
  let l = floor64 left
  let t = floor64 top
  let off = placed
  for j in start..end {
    let g = r.glyphs[j]
    let p = scene.Placement { u32 g.id, i32 (fixed (g.pen + g.dx - pen) - l * 64), i32 ((base - t) * 64 - fixed g.dy) }
    store placements placed p
    placed = placed + scene.PLACEMENT
  }
  let shown = clusterat r told
  var said = clusterat r upto - shown
  if said < 0 || placed - off + said > scene.store.TEXT_MAX then said = 0
  for b in 0..said { placements[placed + b] = r.source[shown + b] }
  placed = placed + said
  let node = scene.Node { kind = scene.GlyphRun, parent = parent, x = f32 (x + i32 l), y = f32 (y + i32 t), w = f32 (-floor64 (-right) - l), h = f32 (-floor64 (-bottom) - t), em = EM, weight = (if first.emoji then 0 else u32 (r.coord + std.text.variation.ONE)), color = els[i].color, resource = (if first.emoji then std.text.noto.name () else std.text.fontname), saidsize = u32 said }
  if queue id node off (placed - off) then want i
}

-- The three dots a cut line ends in, at the weight of the line cut last.
global dots std.text.Run

global dotted bool

fn dotsat coord int = {
  if dotted && dots.coord == coord then return
  dots = std.text.shape "..." coord
  dotted = true
}

-- A cut line's nodes: the whole line, placed along the element's width
-- as it says, where it fits; else the glyphs that leave room for three
-- dots, and the dots after them.
fn emitcut i int, parent u32, x i32, y i32 = {
  let r = ref lines[els[i].off].run
  let room = els[i].w * 64
  var n = r.glyphs.len
  var shift = 0
  if fixed r.advance <= room then shift = (els[i].w - across r.advance) * int (u32 els[i].b.along) / 2 else {
    dotsat r.coord
    n = 0
    while n < r.glyphs.len && fixed (r.glyphs[n].pen + r.glyphs[n].advance) + fixed dots.advance <= room {
      n = n + 1
    }
  }
  var j = 0
  var told = 0
  while j < n {
    let last, upto = packetend r j n told
    packet i parent (x + i32 shift) y r 0 j last 16 told upto
    j = last
    told = upto
  }
  if n == r.glyphs.len || fixed dots.advance > room then return
  let end = if n == 0 then 0 else r.glyphs[n - 1].pen + r.glyphs[n - 1].advance
  packet i parent x y (ref dots) (-end) 0 dots.glyphs.len 8 0 dots.glyphs.len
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
  while last < end && last - start < most && r.glyphs[last].emoji == r.glyphs[start].emoji {
    last = last + 1
  }
  last, upto
}

fn emit i int, parent u32, x0 i32, y i32 = {
  if els[i].cut then {
    emitcut i parent x0 y
    return
  }
  let r = ref lines[els[i].off].run
  let high = els[i].lineheight
  let x = x0
  var s = 0
  var row = 0
  while s < r.glyphs.len {
    var end = r.glyphs.len
    var next = end
    if els[i].wrap then {
      let stop, after = wrap r s els[i].w
      end = stop
      next = after
    }
    var j = s
    var told = s
    while j < end {
      let last, upto = packetend r j end told
      packet i parent x (y + i32 (high * row)) r r.glyphs[s].pen j last 16 told upto
      j = last
      told = upto
    }
    row = row + 1
    s = next
  }
}

-- A field with key k, f's (std.ui.Field): a box as boxstyle says, the
-- whole of it the field's to press, with the field's text in color at
-- the weight coord inside its padding and, while it is empty, hint in
-- hintcolor. flags are the scene's (std.scene.FIELD_MULTI and the
-- others); a secret field is of one line, and the scene refuses one of
-- many. A field of one line is a line high in its padding, and one
-- of many lines as high as its rows, no less than the box's minh and no
-- more than its maxh, unless the box says a height. True when this
-- description reads the field's text submitted (std.ui.fieldread).
fn field k int, f ref Field, boxstyle Box, color u64, hint str, hintcolor u64, coord int, flags u32 -> bool = {
  if flags & scene.FIELD_SECRET != 0 && flags & scene.FIELD_MULTI != 0 then panic "ui: FAILED: a secret field is of one line\n"
  let t = fieldfor f
  var bb = boxstyle
  bb.clip = false
  bb.scroll = false
  bb.row = false
  bb.along = Start
  bb.across = Start
  if bb.h == 0 then {
    let rows = if t >= 0 && flags & scene.FIELD_MULTI != 0 then max 1 (fieldtab[t].high / LINE) else 1
    bb.h = rows * LINE + 2 * (bb.pad + bb.pady)
    if bb.maxh > 0 then bb.h = min bb.h bb.maxh
    bb.h = max bb.h bb.minh
  }
  bb.minh = 0
  bb.maxh = 0
  key k
  enter bb
  if sunk > 0 || t < 0 then {
    if t >= 0 then fieldtab[t].parked = describing
    leave ()
    return false
  }
  els[current].fieldid = f.id
  els[current].fieldflags = flags
  els[current].coord = coord
  els[current].color = color
  if hint.len > 0 then { let _ = line hint hintcolor NOWRAP coord }
  leave ()
  fieldread f t
}
