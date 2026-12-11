-- The kit's indexed packets as the compositor receives, places and selects them.
-- A selection spans packets and rows but neither an adjacent label nor a button.
global shown std.scene.store.Frame

const EXPECTED str = "green   grass\r\n\nblue flowers"

global longtext arr 490 byte

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- A point inside the glyph that starts at this byte in the frozen frame.
fn glyphpoint bytepos int -> f32, f32 = {
  use std.scene.selection
  for i in 0..selection.lines.len {
    let l = selection.lines[i]
    for k in l.first..l.end {
      let q = selection.stops[k]
      if q.offset == bytepos then return q.x + 1, l.top + 1
    }
  }
  assert false
  0, 0
}

fn firstspan line int, lo int, hi int -> float, float = {
  var cursor = std.scene.selection.lines[line].first
  let a, b = std.scene.selection.span line lo hi (ref cursor)
  a, b
}

fn granular group int = {
  use std.scene.selection
  let x, y = glyphpoint 10
  let left, top = glyphpoint 0
  let right, bottom = glyphpoint 17
  assert selection.start (ref shown) group x y 1000000000
  assert selection.start (ref shown) group x y 1100000000
  assert same (selection.bytes ()) "grass"
  selection.move (ref shown) right bottom
  assert same (selection.bytes ()) "grass\r\n\nblue"
  selection.move (ref shown) left top
  assert same (selection.bytes ()) "green   grass"
  selection.move (ref shown) x y
  assert same (selection.bytes ()) "grass"
  assert selection.start (ref shown) group x y 1200000000
  assert same (selection.bytes ()) "green   grass\r\n"
  selection.move (ref shown) right bottom
  assert same (selection.bytes ()) "green   grass\r\n\nblue "
  selection.move (ref shown) left top
  assert same (selection.bytes ()) "green   grass\r\n"
  assert selection.start (ref shown) group x y 2200000000
  assert selection.anchor == selection.head
}

-- The source word bc occupies two disjoint intervals of the row.
fn reordered -> arr 56 byte = {
  var letter = arr 56 byte
  store letter 4 (i32 1920)
  store letter 16 (i32 640)
  store letter 40 (i32 1280)
  for i in 0..4 {
    letter[48 + i] = byte i
    letter[52 + i] = "a bc"[i]
  }
  letter
}

fn main = {
  use std.scene std.scene.selection std.scene.store std.ui
  ui.start { kind = scene.MsgInfo, w = 600, h = 600 } (arr 32 byte)
  store.make 0
  longtext[0] = 97
  for n in 0..244 {
    longtext[1 + n * 2] = 204
    longtext[2 + n * 2] = 129
  }
  longtext[489] = 90
  ui.describe {
    ui.box { w = 52 } { ui.selectable EXPECTED 0 }
    ui.para "plain" 0
    let _ = ui.press 1 { w = 180, h = 32 } { ui.selectable "button" 0 }
    ui.box { w = 240 } { ui.selectable longtext 0 }
    ui.box { w = 100 } { ui.selectable "\n\r\n" 0 }
  }
  ui.changes { remove id n payload => ui_library.taken remove id n payload }
  store.open (ref shown) 1 1 1 1
  store.place (ref shown) 0 { x0 = 0, y0 = 0, x1 = 600, y1 = 600 } 0
  shown.drawn = shown.rows.len
  shown.above = shown.drawn
  var groups = 0
  for i in 0..shown.drawn {
    let r = ref shown.rows[i]
    let n = r.tree.node
    if n.kind == scene.Group && n.flags & scene.NODE_SELECTABLE != 0 then {
      groups = groups + 1
      let x = r.tree.x + 1
      let y = r.tree.y + 1
      assert store.pick (ref shown) x y store.PICK_SELECT == i
      assert selection.start (ref shown) i x y 1
      selection.move (ref shown) 10000 10000
      assert same (selection.bytes ()) (if groups == 1 then EXPECTED else if groups == 2 then longtext[0..490] else "\n\r\n")
      if groups == 1 then {
        assert selection.lines.len >= 3
        assert selection.permitted (ref shown) false && !selection.permitted (ref shown) true
        var soft = false
        for line in 0..selection.lines.len - 1 {
          let l = selection.lines[line]
          let next = selection.stops[selection.lines[line + 1].first].offset
          if next > l.after && selection.source[l.after] == 32 then {
            let left, right = firstspan line l.after next
            assert left == right
            soft = true
          }
        }
        assert soft
        granular i
        assert selection.start (ref shown) i x y 3300000000
        selection.move (ref shown) 10000 10000
        let packet = selection.lines[0].packet
        let record = ref shown.rows[packet].tree
        let bytepos = int (record.node.textsize - record.node.saidsize)
        let old = record.text[bytepos]
        shown.id = 2
        record.text[bytepos] = 120
        assert !selection.index (ref shown)
        assert same (selection.bytes ()) EXPECTED
        shown.id = 1
        record.text[bytepos] = old
        assert selection.permitted (ref shown) false
        shown.id = 2
        record.text[bytepos] = 120
        selection.displayed (ref shown)
        assert selection.owner < 0
        shown.id = 1
        record.text[bytepos] = old
      }
      if groups == 3 then {
        let left, right = firstspan 0 0 1
        assert right - left == 4
        let cr, lf = firstspan 1 1 3
        assert lf - cr == 4
        let a, b = firstspan 0 1 3
        assert a == b
      }
      if groups == 2 then {
        assert selection.stops.len == 2
        assert selection.stops[1].offset == 489
      }
    } else if n.kind == scene.GlyphRun && n.flags & scene.NODE_SELECTABLE == 0 then {
      assert !selection.start (ref shown) (store.pick (ref shown) (r.tree.x + 1) (r.tree.y + 1) store.PICK_SELECT) (r.tree.x + 1) (r.tree.y + 1) 1
    }
  }
  assert groups == 3
  var n = scene.Node { id = 500, kind = scene.GlyphRun, resource = std.text.fontname, em = 13, weight = 16384, flags = scene.NODE_SELECTABLE, textsize = 15, saidsize = 2 }
  var p = arr 15 byte
  p[13] = 195
  p[14] = 169
  assert store.put 0 n p 0 scene.NoReason == scene.NoReason
  p[12] = 1
  assert store.put 0 n p 0 scene.NoReason == scene.BadText
  p[12] = 3
  assert store.put 0 n p 0 scene.NoReason == scene.BadText
  p[12] = 0
  p[14] = 0
  assert store.put 0 n p 0 scene.NoReason == scene.BadText
  n.textsize = 2
  assert store.put 0 n "xy" 0 scene.NoReason == scene.NoReason
  n.flags = 0
  assert store.put 0 n "xy" 0 scene.NoReason == scene.BadText
  var highlight = scene.Node { id = 501, kind = scene.Box, flags = scene.NODE_SELECTABLE }
  assert store.put 0 highlight "" 0 scene.NoReason == scene.NoReason
  highlight.flags = scene.NODE_SELECTABLE | scene.NODE_INPUT
  assert store.put 0 highlight "" 0 scene.NoReason == scene.BadKind
  highlight.flags = scene.NODE_SELECTABLE
  highlight.paint = scene.BackdropPaint
  assert store.put 0 highlight "" 0 scene.NoReason == scene.BadKind
  let ok = scene.NoReason
  assert store.put 0 { id = 503, kind = scene.Surface, w = 64, h = 20 } "" 0 ok == ok
  assert store.put 0 { id = 504, parent = 503, kind = scene.Group, flags = scene.NODE_SELECTABLE, w = 64, h = 20 } "" 0 ok == ok
  let letter = reordered ()
  assert store.put 0 { id = 505, parent = 504, kind = scene.GlyphRun, flags = scene.NODE_SELECTABLE, resource = std.text.fontname, em = 13, weight = 16384, w = 40, h = 16, textsize = 56, saidsize = 4 } letter 0 ok == ok
  store.open (ref shown) 3 1 1 1
  store.place (ref shown) 0 { x1 = 600, y1 = 600 } 0
  shown.above = shown.rows.len
  store.above (ref shown) { x1 = 600, y1 = 600 }
  shown.drawn = shown.rows.len
  let edge = scene.SURFACE_EDGE + 1
  let hit = store.pick (ref shown) edge edge store.PICK_SELECT
  assert hit >= shown.above && shown.rows[hit].tree.node.id == 504
  assert selection.start (ref shown) hit edge edge 1
  assert selection.start (ref shown) hit edge edge 2
  assert same (selection.bytes ()) "bc"
  var stop = selection.lines[0].first
  let first, middle = selection.span 0 2 4 (ref stop)
  let third, end = selection.span 0 2 4 (ref stop)
  assert third - first == 20 && end - first == 30
  let second, last = firstspan 0 0 1
  assert middle - first == 10 && last - second == 10 && second - first == 30
  let caret, _ = selection.hit (f32 last) edge
  assert caret == 1
  selection.move (ref shown) 60 15
  assert selection.permitted (ref shown) true
  store.endsurface (store.node 0 503)
  assert !selection.permitted (ref shown) true
  print "ui_selection: exact wrapped and long-cluster bytes, scoped hits and packet validation\n"
}
