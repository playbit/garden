-- Reconcile real kit descriptions and inspect the same scene bytes that
-- Home's local display and a remote compositor consume.
global field std.ui.latin.Field

global width int = 600
global index int

fn describe = {
  std.ui.describe { index = std.ui.latin.line field.text[0..field.len] 0x3C00000000000000 width 0 }
  std.ui.changes { remove id n bytes => }
}

-- Placement 21 (the mark on x) goes into the second 256-byte payload.
-- Reflow the same line without splitting the base and mark.
fn main = {
  var name = arr 32 byte
  std.ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 600, h = 100 } name name
  assert std.ui.latin.insert (ref field) "iiiiiiiiiiiiiiiiiiiix́->"
  describe ()
  assert std.ui.latin.shapes == 1
  var packets = 0
  var run = std.text.shape field.text[0..field.len] 0
  var j = 0
  for i in 0..std.ui.nout {
    let o = ref std.ui.outs[i]
    if o.n.kind != std.scene.GlyphRun then continue
    packets = packets + 1
    let payload = std.ui.payload o
    for k in 0..payload.len / std.scene.PLACEMENT {
      let p = k * std.scene.PLACEMENT
      let g = try decode std.scene.Placement payload[p..p + std.scene.PLACEMENT]
      let unsplit = run.glyphs[j]
      assert int g.id == unsplit.id
      assert int o.n.x * 64 + int g.x == std.ui.latin.fixed (unsplit.pen + unsplit.dx)
      assert int o.n.y * 64 + int g.y == std.ui.latin.BASELINE * 64 - std.ui.latin.fixed unsplit.dy
      j = j + 1
    }
  }
  assert packets == 2 && j == run.glyphs.len && run.glyphs[20].cluster == run.glyphs[21].cluster
  let before = std.ui.els[index].w
  describe ()
  assert std.ui.records == 0 && std.ui.latin.shapes == 1
  assert std.ui.latin.insert (ref field) "W"
  describe ()
  let after = std.ui.els[index].w
  let last = ref std.ui.outs[std.ui.nout - 1]
  assert after > before && std.ui.puts == 1 && std.ui.latin.shapes == 2
  assert int last.n.x + int last.n.w == after
  print "latinfield: " j " glyphs in two matching payloads; unchanged: 1 shape, 0 records; edited: 2 shapes, 1 put; width " before " -> " after "\n"
  width = 36
  describe ()
  assert std.ui.latin.shapes == 2 && std.ui.els[index].h > std.ui.latin.HEIGHT
  print "latinfield: reflow " std.ui.els[index].w "x" std.ui.els[index].h " reused the edited run\n"
  hitbounds ()
  editboundaries ()
  var marked = std.text.shape "->́" 0
  assert std.text.caretx marked 1 == marked.advance / 2
  assert std.text.hitbyte marked (marked.advance / 2) == 1
  var spaced = std.text.shape "A ́W" 0
  let end, next = std.ui.latin.wrap spaced 0 14
  let rowend, rownext = std.ui.latin.wrap spaced next 14
  assert end == 3 && next == 3 && rowend == 4 && rownext == 4
  wrapgrapheme ()
  var discretionary = std.ui.latin.Field { }
  assert std.ui.latin.insert (ref discretionary) "x­́"
  discretionary.anchor = std.text.prevstop discretionary.text[0..discretionary.len] discretionary.caret
  assert discretionary.anchor == 3 && std.text.nextstop discretionary.text[0..discretionary.len] 1 == 3
  assert std.ui.latin.insert (ref discretionary) "" && discretionary.len == 3 && discretionary.caret == 3
}

-- Replicate the last narrow line under the scene host and probe its four
-- sides. The payload has many more bytes than the line has scene units.
-- A refused replacement leaves the previously accepted payload intact.
fn hitbounds = {
  std.scene.host.mode = std.scene.host.Mode { w = 200, h = 200, period = 16000000 }
  std.scene.host.clients[0] = std.scene.host.Client { used = true, gen = 1 }
  for i in 0..std.scene.host.NODES {
    push std.scene.host.nodes std.scene.host.Node { n = std.scene.Node { kind = std.scene.Group } }
  }
  let o = ref std.ui.outs[std.ui.nout - 1]
  let bytes = std.ui.payload o
  var n = o.n
  n.id = 1
  n.parent = 0
  n.x = 10
  n.y = 20
  n.flags = std.scene.NODE_INPUT
  n.textsize = u32 bytes.len
  var supplied = copy bytes
  assert std.scene.host.put 0 n supplied 0 == std.scene.NoReason
  store supplied 0 (u32 std.text.inter.GLYPHS)
  std.scene.host.compose 1 0 0 false 2 false
  let frame = ref std.scene.host.snapshots[1]
  let right = 10 + int n.w
  let bottom = 20 + int n.h
  assert (std.scene.host.pickframe frame 10 20 (-1)).node == 1
  assert (std.scene.host.pickframe frame (right - 1) (bottom - 1) (-1)).node == 1
  assert (std.scene.host.pickframe frame 9 20 (-1)).slot < 0
  assert (std.scene.host.pickframe frame right 20 (-1)).slot < 0
  assert (std.scene.host.pickframe frame 10 19 (-1)).slot < 0
  assert (std.scene.host.pickframe frame 10 bottom (-1)).slot < 0
  assert std.scene.host.put 0 n bytes 1 == std.scene.BadText
  assert std.scene.host.put 0 n supplied 0 == std.scene.BadSource
  let stored = ref std.scene.host.nodes[std.scene.host.node 0 n.id]
  for j in 0..bytes.len { assert stored.text[j] == bytes[j] }
  n.srch = u32 (2 * std.text.variation.ONE + 1)
  assert std.scene.host.put 0 n bytes 0 == std.scene.BadSource
  n.srch = o.n.srch
  n.resource[0] = n.resource[0] ^ 1
  assert std.scene.host.put 0 n bytes 0 == std.scene.BadResource
  print "latinfield: final row " n.w "x" n.h ", four hit edges and malformed placement refusals passed\n"
}

-- A missing combining glyph still belongs to its Latin base. Rejected
-- multiline pastes preserve the selection and the original UTF-8.
fn editboundaries = {
  var f = std.ui.latin.Field { }
  assert std.ui.latin.insert (ref f) "x⃗"
  assert std.text.nextstop f.text[0..f.len] 0 == 4
  f.anchor = std.text.prevstop f.text[0..f.len] f.caret
  assert f.anchor == 0 && std.ui.latin.insert (ref f) "" && f.len == 0
  assert std.ui.latin.insert (ref f) "abc"
  f.anchor = 1
  assert !std.ui.latin.insert (ref f) "onetwo"
  assert !std.ui.latin.insert (ref f) "one two"
  assert !std.ui.latin.insert (ref f) "one two"
  assert f.len == 3 && f.anchor == 1 && f.caret == 3 && std.ui.latin.identical f.text[0..3] "abc"
}

-- The bundled face shapes a non-joiner in its own cluster. Editing
-- keeps it and the arrow mark on the preceding base, including when
-- that base is the last character of a ligature.
fn wrapgrapheme = {
  var empty = std.text.shape "" 0
  let emptyend, emptynext = std.ui.latin.wrap empty 0 12
  assert emptyend == 0 && emptynext == 0
  let s = "x‌⃗W"
  var r = std.text.shape s 0
  assert r.glyphs[1].cluster == 1 && std.text.nextstop s 0 == 7
  let end, next = std.ui.latin.wrap r 0 12
  assert end == 3 && next == 3 && r.glyphs[next].cluster == 7
  var arrow = std.text.shape "->‌⃗W" 0
  let last, after = std.ui.latin.wrap arrow 0 14
  assert last == 3 && after == 3 && arrow.glyphs[after].cluster == 8
}
