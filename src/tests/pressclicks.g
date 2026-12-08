-- tests.pressclicks: a click on a std.ui.press is one clicked, however
-- many come before one description. Three presses and releases on a
-- button, as POINTER messages before one description, are three clicks:
-- each press reads one, and the ones after it wait for the next
-- description, run again or at the next frame. A program that describes
-- again on a click takes all three in one frame; one that does not takes
-- one a frame, and the kit asks for the next while clicks wait. The keys
-- that come between the presses keep their place: a description reads
-- the keys up to the next press, and the click after them comes with a
-- later one. 70 keys before one description are 70, in two descriptions
-- of KEYS. A click that waits
-- is read by its press's key after the clicks before it took effect:
-- rows keyed by std.ui.key, each with a press that deletes it, lose the
-- two clicked. 63 clicks, a key and one more click fill the 128 inputs
-- but for the last click's up: its down is lost, with a line on the log,
-- so that no press is left held. A press whose button goes for a frame
-- and comes back before the button's up ends where it went: no click.
-- 127 keys and a click leave no press held either. Who has the keys,
-- and what a key does to a field, is the scene's (tests.scenefield,
-- tests.fieldclient, tests.uifields). No compositor:
-- ./run.sh incognito=1 _build/tests/pressclicks.g.bin
-- run: pressclicks: next frame: 1 click, due true
-- run: pressclicks: next frame: 2 clicks, due true
-- run: pressclicks: next frame: 3 clicks, due false
-- run: pressclicks: described again: 3 clicks, due false
-- run: pressclicks: x, a click, x x: 1 key with no click, then the click, then 2 keys
-- run: pressclicks: 70 x: 64 keys in one description, 6 in the next
-- run: pressclicks: rows 10 20 30 40 keyed by value, deletes on rows 0 and 1: 30 40
-- run: pressclicks: a press whose button goes and comes back before its up: 0 clicks, held false
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: pressclicks: 63 clicks, x, a click: 63 clicked, held false, due false
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: pressclicks: 127 keys, then a click: held false, due false

global button u32
global clicks int
global redescribe bool
global keys int
global rowsmode bool
global rows arr 4 int
global rown int
global rowpress arr 4 u32
global hidebutton bool

const KEY_X u32 = 45

fn main = {
  use std.ui
  var name = arr 32 byte
  ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 400, h = 100 } name
  frame ()
  assert button != 0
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
  frame ()
  print "pressclicks: described again: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
  redescribe = false
  order ()
  deleterows ()
  frame ()
  vanishing ()
  frame ()
  clicks = 0
  for _ in 0..63 { click button }
  key KEY_X
  click button
  for _ in 0..70 { if ui.changed then frame () }
  print "pressclicks: 63 clicks, x, a click: " clicks " clicked, held " (ui.held != 0) ", due " ui.changed "\n"
  assert clicks == 63 && ui.held == 0 && !ui.changed
  for _ in 0..127 { key KEY_X }
  click button
  for _ in 0..8 { if ui.changed then frame () }
  print "pressclicks: 127 keys, then a click: held " (ui.held != 0) ", due " ui.changed "\n"
  assert ui.held == 0 && !ui.changed
}

-- A key, a click and two keys before one description: the key alone,
-- then the click, then the two keys, each in a description of its own.
-- And more keys than KEYS.
fn order = {
  use std.ui
  clicks = 0
  key KEY_X
  click button
  key KEY_X
  key KEY_X
  frame ()
  assert keys == 1 && clicks == 0 && ui.changed
  frame ()
  assert keys == 0 && clicks == 1 && ui.changed
  frame ()
  assert keys == 2 && clicks == 1 && !ui.changed
  print "pressclicks: x, a click, x x: 1 key with no click, then the click, then 2 keys\n"
  for _ in 0..70 { key KEY_X }
  frame ()
  let first = keys
  assert ui.changed
  frame ()
  print "pressclicks: 70 x: " first " keys in one description, " keys " in the next\n"
  assert first == ui.KEYS && keys == 70 - ui.KEYS && !ui.changed
}

-- The button down, read; the button gone for a frame and back, under
-- the same key; then its up, which the compositor sends to the node it
-- pressed: no click, and nothing held.
fn vanishing = {
  clicks = 0
  pointer button std.scene.PointerDown
  frame ()
  hidebutton = true
  frame ()
  hidebutton = false
  frame ()
  pointer button std.scene.PointerUp
  settle ()
  print "pressclicks: a press whose button goes and comes back before its up: " clicks " clicks, held " (std.ui.held != 0) "\n"
  assert clicks == 0 && std.ui.held == 0
}

-- Four rows keyed by their value, each with a press that deletes it:
-- clicks on the first two before one description delete those two, the
-- second read after the first moved the rows.
fn deleterows = {
  rowsmode = true
  rows = arr 4 int
  for i in 0..4 { rows[i] = 10 * (i + 1) }
  rown = 4
  frame ()
  click rowpress[0]
  click rowpress[1]
  settle ()
  print "pressclicks: rows 10 20 30 40 keyed by value, deletes on rows 0 and 1:"
  for i in 0..rown { print " " rows[i] }
  print "\n"
  assert rown == 2 && rows[0] == 30 && rows[1] == 40
  rowsmode = false
}

-- Descriptions until none is due, at most eight.
fn settle = { for _ in 0..8 { if std.ui.changed then frame () } }

-- A press and a release on a node, as the compositor sends them.
fn click node u32 = {
  pointer node std.scene.PointerDown
  pointer node std.scene.PointerUp
}

fn pointer node u32, what std.scene.PointerAction = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = node, button = std.scene.BUTTON_LEFT, x = 4, y = 4 })
fn key code u32 = std.ui.handle (encode std.scene.Key { kind = std.scene.MsgKey, code = code, value = std.scene.KeyDown })

-- A description of the window, and what it sent worked out: the button's
-- node is the box as wide as it, and a row's press is the box as wide
-- as DELETE at its row's place.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { remove id n _ =>
    if !remove && n.kind == std.scene.Box && n.w == f32 WIDTH then button = id
    if !remove && n.kind == std.scene.Box && n.w == f32 DELETE && n.y >= 0 && int n.y / ROWH < 4 then rowpress[int n.y / ROWH] = id
  }
}

const WIDTH u32 = 100
const DELETE u32 = 40
const ROWH int = 24

-- The button, and on a click one more counted, and the keys this
-- description reads counted. Or the
-- rows, each a box keyed by its value with a press that deletes its row
-- and describes the window again, as a click that changes state does.
fn view = {
  use std.ui
  keys = ui.keyn
  if rowsmode then {
    var gone = -1
    for i in 0..rown {
      ui.key rows[i]
      ui.box ui.Box { row = true, w = 200, h = ROWH } {
        let p = ui.press 1 ui.Box { w = int DELETE, h = ROWH } { }
        if p.clicked then gone = i
      }
    }
    if gone < 0 then return
    for j in gone + 1..rown { rows[j - 1] = rows[j] }
    rown = rown - 1
    ui.again ()
    return
  }
  var p = ui.Press { }
  if !hidebutton then { p = ui.press 1 ui.Box { w = int WIDTH, h = 24 } { } }
  if !p.clicked then return
  clicks = clicks + 1
  if redescribe then ui.again ()
}
