-- Reconcile real kit descriptions and inspect the same scene bytes that
-- Home's local display and a remote compositor consume.
global line arr 256 byte

global len int
global width int = 600
global index int

fn describe = {
  std.ui.describe { index = std.ui.latin.line line[0..len] 0x3C00000000000000 width 0 }
  std.ui.changes { _ _ _ _ => }
}

-- The line is s longer.
fn typed s str = {
  for i in 0..s.len { line[len + i] = s[i] }
  len = len + s.len
}

-- The line is two packets: the first says the line and has room for
-- 19 of its glyphs beside it, and the second is the rest of them and
-- says nothing. Reflow the same line without splitting the base and
-- mark.
fn main = {
  use std.ui std.ui.latin std.scene std.text
  var name = arr 32 byte
  ui.start { kind = scene.MsgInfo, w = 600, h = 100 } name
  typed "iiiiiiiiiiiiiiiiiiiix́->"
  describe ()
  assert latin.shapes == 1
  var packets = 0
  var rowfirst = u32 0
  var run = text.shape line[0..len] 0
  var j = 0
  for i in 0..ui.nout {
    let o = ref ui.outs[i]
    if o.n.kind != scene.GlyphRun then continue
    if packets == 0 then rowfirst = o.id
    assert o.n.rowfirst == rowfirst
    packets = packets + 1
    let payload = ui.payload o
    let glyphs = payload.len - int o.n.saidsize
    assert int o.n.saidsize == (if packets == 1 then len else 0)
    for b in glyphs..payload.len { assert payload[b] == line[b - glyphs] }
    if packets == 1 then assert glyphs == 19 * scene.PLACEMENT
    for k in 0..glyphs / scene.PLACEMENT {
      let p = k * scene.PLACEMENT
      let g = try decode scene.Placement payload[p..p + scene.PLACEMENT]
      let unsplit = run.glyphs[j]
      assert int g.id == unsplit.id
      assert int o.n.x * 64 + int g.x == latin.fixed (unsplit.pen + unsplit.dx)
      assert int o.n.y * 64 + int g.y == (latin.LINE / 2 + latin.RISE) * 64 - latin.fixed unsplit.dy
      j = j + 1
    }
  }
  assert packets == 2 && j == run.glyphs.len && run.glyphs[20].cluster == run.glyphs[21].cluster
  let before = ui.els[index].w
  describe ()
  assert ui.records == 0 && latin.shapes == 1
  typed "W"
  describe ()
  let after = ui.els[index].w
  let last = ref ui.outs[ui.nout - 1]
  assert after > before && ui.puts == 2 && latin.shapes == 2
  assert int last.n.x + int last.n.w == after
  print "latin_field: " j " glyphs in two matching payloads; unchanged: 1 shape, 0 records; edited: 2 shapes, 2 puts; width " before " -> " after "\n"
  width = 36
  describe ()
  assert latin.shapes == 2 && ui.els[index].h > latin.LINE
  print "latin_field: reflow " ui.els[index].w "x" ui.els[index].h " reused the edited run\n"
  hitbounds ()
  stops ()
  var marked = text.shape "->́" 0
  assert text.caretx marked 1 == marked.advance / 2
  assert text.hitbyte marked (marked.advance / 2) == 1
  var spaced = text.shape "A ́W" 0
  let marks = latin.breakmap spaced.source
  let end, next = latin.wrap spaced marks 0 14
  let rowend, rownext = latin.wrap spaced marks next 14
  assert end == 3 && next == 3 && rowend == 4 && rownext == 4
  wrapgrapheme ()
  breakplaces ()
  hardlines ()
}

-- Replicate the last narrow line under the scene host and probe its four
-- sides. The payload has many more bytes than the line has scene units.
-- A refused replacement leaves the previously accepted payload intact.
fn hitbounds = {
  use std.scene std.scene.host std.ui
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  scene.store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  scene.store.stamps[0] = scene.store.Stamp { gen = 1 }
  scene.store.make 0
  let o = ref ui.outs[ui.nout - 1]
  let bytes = ui.payload o
  var n = o.n
  n.id = 1
  n.parent = 0
  n.x = 10
  n.y = 20
  n.flags = scene.NODE_INPUT
  n.textsize = u32 bytes.len
  var supplied = copy bytes
  assert scene.store.put 0 n supplied 0 scene.NoReason == scene.NoReason
  store supplied 0 (u32 std.text.inter.GLYPHS)
  host.compose 1 1 0 0 false 1 1 1 false
  let frame = ref host.snapshots[1]
  let right = 10 + n.w
  let bottom = 20 + n.h
  assert (host.pickframe frame 10 20 (-1)).node == 1
  assert (host.pickframe frame (right - 0.25) (bottom - 0.25) (-1)).node == 1
  assert (host.pickframe frame 9.75 20 (-1)).slot < 0
  assert (host.pickframe frame right 20 (-1)).slot < 0
  assert (host.pickframe frame 10 19.75 (-1)).slot < 0
  assert (host.pickframe frame 10 bottom (-1)).slot < 0
  assert scene.store.put 0 n bytes 1 scene.NoReason == scene.BadText
  let says = n.saidsize
  n.saidsize = says + 1
  assert says > 0 && scene.store.put 0 n bytes 0 scene.NoReason == scene.BadText
  n.saidsize = n.textsize
  assert scene.store.put 0 n bytes 0 scene.NoReason == scene.BadText
  n.saidsize = says
  assert scene.store.put 0 n supplied 0 scene.NoReason == scene.BadSource
  let stored = ref scene.store.nodes[scene.store.node 0 n.id]
  for j in 0..bytes.len { assert stored.text[j] == bytes[j] }
  n.weight = u32 (2 * std.text.variation.ONE + 1)
  assert scene.store.put 0 n bytes 0 scene.NoReason == scene.BadSource
  n.weight = o.n.weight
  n.resource[0] = n.resource[0] ^ 1
  assert scene.store.put 0 n bytes 0 scene.NoReason == scene.BadResource
  print "latin_field: final row " (int n.w) "x" (int n.h) ", four hit edges and malformed placement and said-size refusals passed\n"
}

-- A missing combining glyph still belongs to its Latin base, and a
-- mark after a soft hyphen is a stop of its own.
fn stops = {
  use std.text
  let arrow = "x⃗"
  let before, _ = text.prevstop arrow 4
  assert text.nextstop arrow 0 == 4 && before == 0
  let soft = "x­́"
  let mark, _ = text.prevstop soft 5
  assert mark == 3 && text.nextstop soft 1 == 3
}

-- The bundled face shapes a non-joiner in its own cluster. Editing
-- keeps it and the arrow mark on the preceding base, including when
-- that base is the last character of a ligature.
fn wrapgrapheme = {
  use std.ui.latin std.text
  var empty = text.shape "" 0
  let emptyend, emptynext = latin.wrap empty (latin.breakmap empty.source) 0 12
  assert emptyend == 0 && emptynext == 0
  let s = "x‌⃗W"
  var r = text.shape s 0
  assert r.glyphs[1].cluster == 1 && text.nextstop s 0 == 7
  let end, next = latin.wrap r (latin.breakmap r.source) 0 12
  assert end == 3 && next == 3 && r.glyphs[next].cluster == 7
  var arrow = text.shape "->‌⃗W" 0
  let last, after = latin.wrap arrow (latin.breakmap arrow.source) 0 14
  assert last == 3 && after == 3 && arrow.glyphs[after].cluster == 8
}

-- Use the last legal opportunity when part of the next word would fit.
-- An over-wide word still advances at a whole grapheme.
fn breakplaces = {
  breakat "well-known" 5
  breakat "garden/field" 7
  breakat "name—value" 7
  keptword "Use ($12,345.67)" 15
  keptword "Use 24 seats" 8
  var long = std.text.shape "ẂWW" 0
  let end, next = std.ui.latin.wrap (ref long) (std.ui.latin.breakmap long.source) 0 1
  assert end == next && long.glyphs[next].cluster == std.text.nextstop long.source 0
}

fn breakat sample str, edge int = {
  use std.ui.latin
  var run = std.text.shape sample 0
  let width = latin.across (std.text.caretx (ref run) (edge + 1))
  let end, next = latin.wrap (ref run) (latin.breakmap sample) 0 width
  assert end == next && run.glyphs[next].cluster == edge
}

-- Only the space after "Use" is a legal break before inside. The
-- separator is absent from the first row and the next row begins
-- with the intact amount or the pair joined by a no-break space.
fn keptword sample str, inside int = {
  use std.ui.latin
  var run = std.text.shape sample 0
  let width = latin.across (std.text.caretx (ref run) inside)
  let end, next = latin.wrap (ref run) (latin.breakmap sample) 0 width
  assert run.glyphs[end].cluster == 3 && run.glyphs[next].cluster == 4
}

-- Mandatory separators end a paragraph before its glyphs are shaped.
-- A leading mark on the next line keeps its own byte and the last
-- separator leaves one empty line, as a final LF does.
fn hardlines = {
  use std.ui std.ui.latin
  let sample = "W ́X\r\nW"
  var shaped = std.text.shape sample 0
  let marks = latin.breakmap sample
  let stop, next = latin.wrap (ref shaped) marks 0 500
  assert shaped.glyphs[stop].cluster == 1 && shaped.glyphs[next].cluster == 4
  let end, after = std.text.line_break.paragraph sample 0
  assert end == 1 && after == 4
  ui.describe { ui.box { w = 1 } { ui.para sample 0 } }
  var n = 0
  for i in 0..ui.count {
    if ui.els[i].kind != ui.TextElement then continue
    let run = ref latin.lines[ui.els[i].off].run
    if n == 1 then assert latin.identical run.source "́X" else assert latin.identical run.source "W"
    n = n + 1
  }
  assert n == 3
  let height = ui.els[1].h
  ui.describe { ui.box { w = 1 } { ui.para "W\ńX\nW\n" 0 } }
  assert ui.els[1].h == height
}
