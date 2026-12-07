-- tests.pressclicks: a click on a std.ui.press is one clicked, however
-- many come before one description. Three presses and releases on a
-- button, as POINTER messages before one description, are three clicks:
-- each press reads one, and the ones after it wait for the next
-- description, run again or at the next frame. A program that describes
-- again on a click takes all three in one frame; one that does not takes
-- one a frame, and the kit asks for the next while clicks wait. The keys
-- that come between the clicks keep their place: a field a click gives
-- the keys edits those typed after that click and before the next, and a
-- key typed before any click is not the clicked field's. A click takes
-- its place among the keys at its release: a key typed while a press is
-- held goes where the clicks before it gave the keys. 70 keys before one
-- description are 70, in two descriptions of KEYS. 129 clicks are 128,
-- and the log says that the rest are lost. No compositor:
-- ./run.sh incognito=1 _build/tests/pressclicks.g.bin
-- run: pressclicks: next frame: 1 click, due true
-- run: pressclicks: next frame: 2 clicks, due true
-- run: pressclicks: next frame: 3 clicks, due false
-- run: pressclicks: described again: 3 clicks, due false
-- run: pressclicks: clicks on A and B, then x: A "" B "x"
-- run: pressclicks: a click on A, x, a click on B: A "x" B ""
-- run: pressclicks: x, then a click on A: A "" B ""
-- run: pressclicks: A has the keys, then a press on B, x, its release: A "x" B ""
-- run: pressclicks: A has the keys, then 70 x: A has 70
-- run: ui: more than 128 clicks and keys wait for a description: the rest are lost
-- run: pressclicks: 129 clicks: 128 clicked, due false

global button u32
global fielda u32
global fieldb u32
global clicks int
global redescribe bool
global a std.ui.Field
global b std.ui.Field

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
  frame ()
  print "pressclicks: described again: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
  redescribe = false
  fields ()
  clicks = 0
  for _ in 0..129 { click button }
  for _ in 0..140 { if ui.changed then frame () }
  print "pressclicks: 129 clicks: " clicks " clicked, due " ui.changed "\n"
  assert clicks == 128 && !ui.changed
}

-- Two fields and a key, before one description, in three orders; a key
-- while a press is held; and more keys than KEYS.
fn fields = {
  use std.ui.latin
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
  pointer fieldb std.scene.PointerDown
  key KEY_X
  pointer fieldb std.scene.PointerUp
  settle ()
  say "A has the keys, then a press on B, x, its release"
  assert latin.identical a.text[0..a.len] "x" && latin.identical b.text[0..b.len] ""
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
-- the button and the fields are the RECTs as wide as each.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { remove id n _ =>
    if !remove && n.kind == std.scene.Rect && n.w == WIDTH then button = id
    if !remove && n.kind == std.scene.Rect && n.w == AWIDTH then fielda = id
    if !remove && n.kind == std.scene.Rect && n.w == BWIDTH then fieldb = id
  }
}

const WIDTH u32 = 100
const AWIDTH u32 = 150
const BWIDTH u32 = 160
const INK u64 = 0x3C00000000000000

-- The button, and on a click one more counted; the two fields.
fn view = {
  use std.ui
  let p = ui.press 1 ui.Box { w = int WIDTH, h = 24 }
  ui.close ()
  let _ = ui.field 2 (ref a) ui.Box { w = int AWIDTH, h = 24 } INK
  let _ = ui.field 3 (ref b) ui.Box { w = int BWIDTH, h = 24 } INK
  if !p.clicked then return
  clicks = clicks + 1
  if redescribe then ui.again ()
}
