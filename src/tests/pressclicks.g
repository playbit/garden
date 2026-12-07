-- tests.pressclicks: a click on a std.ui.press is one clicked, however
-- many come before one description. Three presses and releases on a
-- button, as POINTER messages before one description, are three clicks:
-- each press reads one, and the ones after it wait for the next
-- description: the kit asks for the next frame while clicks wait, and a
-- program that describes again on a click takes one a frame all the
-- same, its second pass describing what the click changed. The keys
-- that come between the presses keep their place: a field a press gives
-- the keys edits those typed after the button went down on it and before
-- the next press, and a key typed before any press is not the pressed
-- field's, whether the press is released or still held. 70 keys before
-- one description are 70, in two descriptions of KEYS. A click that waits
-- while a description changes the window's presses is dropped, with a
-- line on the log: rows keyed by their place, each with a press that
-- deletes it and describes again, lose the second of two clicks instead
-- of deleting the row that moved into its place. 65 clicks are 64, and
-- the log says that the rest are lost. No compositor:
-- ./run.sh incognito=1 _build/tests/pressclicks.g.bin
-- run: pressclicks: next frame: 1 click, due true
-- run: pressclicks: next frame: 2 clicks, due true
-- run: pressclicks: next frame: 3 clicks, due false
-- run: pressclicks: described again: 3 clicks in 3 frames, due false
-- run: pressclicks: clicks on A and B, then x: A "" B "x"
-- run: pressclicks: a click on A, x, a click on B: A "x" B ""
-- run: pressclicks: x, then a click on A: A "" B ""
-- run: pressclicks: A has the keys, then a press on B, x, its release: A "" B "x"
-- run: pressclicks: a click on A, x, a press on B held: A "x" B ""
-- run: pressclicks: A has the keys, then 70 x: A has 70
-- run: ui: the window's presses changed while clicks waited: those clicks are dropped
-- run: pressclicks: rows 10 20 30 40, deletes on rows 0 and 1: 20 30 40
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: pressclicks: 65 clicks: 64 clicked, due false

global button u32
global fielda u32
global fieldb u32
global clicks int
global redescribe bool
global a std.ui.Field
global b std.ui.Field
global rowsmode bool
global rows arr 4 int
global rown int
global rowpress arr 4 u32

const KEY_X u32 = 45

fn main = {
  use std.ui
  var name = arr 32 byte
  ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 400, h = 100 } name name
  frame ()
  assert button != 0 && fielda != 0 && fieldb != 0
  for _ in 0..3 { click button }
  frame ()
  print "pressclicks: next frame: " clicks " click, due " ui.changed "\n"
  assert clicks == 1 && ui.changed
  frame ()
  print "pressclicks: next frame: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 2 && ui.changed
  frame ()
  print "pressclicks: next frame: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
  clicks = 0
  redescribe = true
  for _ in 0..3 { click button }
  var frames = 0
  while ui.changed && frames < 8 {
    frame ()
    frames = frames + 1
  }
  print "pressclicks: described again: " clicks " clicks in " frames " frames, due " ui.changed "\n"
  assert clicks == 3 && frames == 3 && !ui.changed
  redescribe = false
  fields ()
  deleterows ()
  frame ()
  clicks = 0
  for _ in 0..65 { click button }
  for _ in 0..70 { if ui.changed then frame () }
  print "pressclicks: 65 clicks: " clicks " clicked, due " ui.changed "\n"
  assert clicks == 64 && !ui.changed
}

-- Two fields and a key, before one description, in three orders; a key
-- while a press is held, released and not; and more keys than KEYS.
fn fields = {
  use std.ui.latin std.scene
  restart ()
  click fielda
  click fieldb
  key KEY_X
  settle ()
  say "clicks on A and B, then x"
  assert latin.identical a.text[0..a.len] "" && latin.identical b.text[0..b.len] "x"
  restart ()
  click fielda
  key KEY_X
  click fieldb
  settle ()
  say "a click on A, x, a click on B"
  assert latin.identical a.text[0..a.len] "x" && latin.identical b.text[0..b.len] ""
  restart ()
  key KEY_X
  click fielda
  settle ()
  say "x, then a click on A"
  assert latin.identical a.text[0..a.len] "" && latin.identical b.text[0..b.len] ""
  restart ()
  click fielda
  settle ()
  pointer fieldb scene.PointerDown
  key KEY_X
  pointer fieldb scene.PointerUp
  settle ()
  say "A has the keys, then a press on B, x, its release"
  assert latin.identical a.text[0..a.len] "" && latin.identical b.text[0..b.len] "x"
  restart ()
  click fielda
  key KEY_X
  pointer fieldb scene.PointerDown
  settle ()
  say "a click on A, x, a press on B held"
  assert latin.identical a.text[0..a.len] "x" && latin.identical b.text[0..b.len] ""
  pointer fieldb scene.PointerUp
  settle ()
  restart ()
  click fielda
  settle ()
  for _ in 0..70 { key KEY_X }
  settle ()
  print "pressclicks: A has the keys, then 70 x: A has " a.len "\n"
  assert a.len == 70
}

-- Both fields empty, and neither has the keys.
fn restart = {
  std.ui.letgo ()
  a = std.ui.Field { }
  b = std.ui.Field { }
}

-- Four rows, each with a press that deletes it, the rows keyed by their
-- place: clicks on the first two before one description delete the
-- first and drop the second, which would name the row that moved up.
fn deleterows = {
  rowsmode = true
  rows = arr 4 int
  for i in 0..4 { rows[i] = 10 * (i + 1) }
  rown = 4
  frame ()
  click rowpress[0]
  click rowpress[1]
  settle ()
  print "pressclicks: rows 10 20 30 40, deletes on rows 0 and 1:"
  for i in 0..rown { print " " rows[i] }
  print "\n"
  assert rown == 3 && rows[0] == 20 && rows[1] == 30 && rows[2] == 40
  rowsmode = false
}

-- Descriptions until none is due, at most eight.
fn settle = { for _ in 0..8 { if std.ui.changed then frame () } }

fn say order str = print "pressclicks: " order ": A \"" a.text[0..a.len] "\" B \"" b.text[0..b.len] "\"\n"

-- A press and a release on a node, as the compositor sends them.
fn click node u32 = {
  pointer node std.scene.PointerDown
  pointer node std.scene.PointerUp
}

fn pointer node u32, what std.scene.PointerAction = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = node, button = std.scene.BUTTON_LEFT, x = 4, y = 4 })
fn key code u32 = std.ui.handle (encode std.scene.Key { kind = std.scene.MsgKey, code = code, value = std.scene.KeyDown })

-- A description of the window, and what it sent worked out: the nodes of
-- the button and the fields are the RECTs as wide as each, and a row's
-- press is the RECT as wide as DELETE at its row's place.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { remove id n _ =>
    if !remove && n.kind == std.scene.Rect && n.w == WIDTH then button = id
    if !remove && n.kind == std.scene.Rect && n.w == AWIDTH then fielda = id
    if !remove && n.kind == std.scene.Rect && n.w == BWIDTH then fieldb = id
    if !remove && n.kind == std.scene.Rect && n.w == DELETE && n.y >= 0 && int n.y / ROWH < 4 then rowpress[int n.y / ROWH] = id
  }
}

const WIDTH u32 = 100
const AWIDTH u32 = 150
const BWIDTH u32 = 160
const DELETE u32 = 40
const ROWH int = 24
const INK u64 = 0x3C00000000000000

-- The button, and on a click one more counted; the two fields. Or the
-- rows, each a box by its place with a press that deletes its row and
-- describes the window again, as a click that changes state does.
fn view = {
  use std.ui
  if rowsmode then {
    var gone = -1
    for i in 0..rown {
      ui.open ui.Box { row = true, w = 200, h = ROWH }
      let p = ui.press 1 ui.Box { w = int DELETE, h = ROWH }
      ui.close ()
      ui.close ()
      if p.clicked then gone = i
    }
    if gone < 0 then return
    for j in gone + 1..rown { rows[j - 1] = rows[j] }
    rown = rown - 1
    ui.again ()
    return
  }
  let p = ui.press 1 ui.Box { w = int WIDTH, h = 24 }
  ui.close ()
  let _ = ui.field 2 (ref a) ui.Box { w = int AWIDTH, h = 24 } INK
  let _ = ui.field 3 (ref b) ui.Box { w = int BWIDTH, h = 24 } INK
  if !p.clicked then return
  clicks = clicks + 1
  if redescribe then ui.again ()
}
