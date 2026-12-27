-- tests.press_clicks: a click on a std.ui.press is one clicked, however
-- many come before one description. Three presses and releases on a
-- button, as POINTER messages before one description, are three clicks:
-- each press reads one, and the ones after it wait for the next
-- description, run again or at the next frame. A program that describes
-- again on a click takes all three in one frame; one that does not takes
-- one a frame, and the kit asks for the next while clicks wait. The keys
-- that come between the presses keep their place: a field a press gives
-- the keys edits those typed after the button went down on it and before
-- the next press, and a key typed before any press is not the pressed
-- field's, whether the press is released or still held. 70 keys before
-- one description are 70, in two descriptions of KEYS. A click that waits
-- is read by its press's key after the clicks before it took effect:
-- rows keyed by std.ui.key, each with a press that deletes it, lose the
-- two clicked. 63 clicks, a key and one more click fill the 128 inputs
-- but for the last click's up: its down is lost, with a line on the log,
-- so that no press is left held. A press whose button goes for a frame
-- and comes back before the button's up ends where it went: no click.
-- In a field scrolled to its caret, two clicks before one description,
-- at its left edge and then at its right, put the caret where one click
-- at the right edge does: the second lands on the text as shown, not as
-- the first click scrolled it. 127 keys and a click leave no press
-- held either. A click that a program made any of, as an agent does with
-- INPUT_WRITE, says so (written), and the person's after it does not.
-- No compositor:
-- ./run.sh incognito=1 _build/tests/press_clicks.g.bin
-- run: press_clicks: next frame: 1 click, due true
-- run: press_clicks: next frame: 2 clicks, due true
-- run: press_clicks: next frame: 3 clicks, due false
-- run: press_clicks: described again: 3 clicks, due false
-- run: press_clicks: clicks on A and B, then x: A "" B "x"
-- run: press_clicks: a click on A, x, a click on B: A "x" B ""
-- run: press_clicks: x, then a click on A: A "" B ""
-- run: press_clicks: A has the keys, then a press on B, x, its release: A "" B "x"
-- run: press_clicks: a click on A, x, a press on B held: A "x" B ""
-- run: press_clicks: A has the keys, then 70 x: A has 70
-- run: press_clicks: rows 10 20 30 40 keyed by value, deletes on rows 0 and 1: 30 40
-- run: press_clicks: a press whose button goes and comes back before its up: 0 clicks, held false
-- run: press_clicks: a scrolled field, clicks at its left and right edges: caret 68, one click at the right edge 68
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: press_clicks: 63 clicks, x, a click: 63 clicked, held false, due false
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: press_clicks: 127 keys, then a click: held false, due false
-- run: press_clicks: written clicks: 010111100

global button u32
global fielda u32
global fieldb u32
global clicks int
global said bool
global redescribe bool
global a std.ui.Field
global atext arr 256 byte = arr 256 byte
global b std.ui.Field
global btext arr 256 byte = arr 256 byte
global rowsmode bool
global rows arr 4 int
global rown int
global rowpress arr 4 u32
global hidebutton bool
global scrollmode bool
global rich std.ui.Field
global richtext arr 256 byte = arr 256 byte
global latinfield u32

fn main = {
  use std.ui
  ui.start { kind = std.scene.MsgInfo, w = 400, h = 100 }
  frame ()
  assert button != 0 && fielda != 0 && fieldb != 0
  for _ in 0..3 { click button }
  frame ()
  print "press_clicks: next frame: " clicks " click, due " ui.changed "\n"
  assert clicks == 1 && ui.changed
  frame ()
  print "press_clicks: next frame: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 2 && ui.changed
  frame ()
  print "press_clicks: next frame: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
  clicks = 0
  redescribe = true
  for _ in 0..3 { click button }
  frame ()
  print "press_clicks: described again: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
  redescribe = false
  fields ()
  deleterows ()
  frame ()
  vanishing ()
  scrolledfield ()
  frame ()
  clicks = 0
  for _ in 0..63 { click button }
  pressx ()
  click button
  for _ in 0..70 { if ui.changed then frame () }
  print "press_clicks: 63 clicks, x, a click: " clicks " clicked, held " (ui.held != 0) ", due " ui.changed "\n"
  assert clicks == 63 && ui.held == 0 && !ui.changed
  for _ in 0..127 { pressx () }
  click button
  for _ in 0..8 { if ui.changed then frame () }
  print "press_clicks: 127 keys, then a click: held " (ui.held != 0) ", due " ui.changed "\n"
  assert ui.held == 0 && !ui.changed
  writing ()
}

-- Clicks by a person and by a program, and the two in one: a digit each,
-- 1 for one that says a program made some of it. A press that a person adds
-- while a program holds the button is still the program's.
-- Both wait for one description.
fn writing = {
  use std.scene
  print "press_clicks: written clicks: "
  said = true
  click button
  settle ()
  by button scene.PointerDown true
  by button scene.PointerUp true
  settle ()
  click button
  settle ()
  by button scene.PointerDown true
  pointer button scene.PointerUp
  settle ()
  pointer button scene.PointerDown
  by button scene.PointerUp true
  settle ()
  by button scene.PointerDown true
  pointer button scene.PointerDown
  pointer button scene.PointerUp
  settle ()
  by button scene.PointerDown true
  by button scene.PointerUp true
  click button
  settle ()
  click button
  settle ()
  print "\n"
  assert std.ui.held == 0
  said = false
}

-- Two fields and a key, before one description, in three orders; a key
-- while a press is held, released and not; and more keys than KEYS.
fn fields = {
  use std.ui.latin std.scene
  restart ()
  click fielda
  click fieldb
  pressx ()
  settle ()
  say "clicks on A and B, then x"
  assert latin.identical atext[0..a.len] "" && latin.identical btext[0..b.len] "x"
  restart ()
  click fielda
  pressx ()
  click fieldb
  settle ()
  say "a click on A, x, a click on B"
  assert latin.identical atext[0..a.len] "x" && latin.identical btext[0..b.len] ""
  restart ()
  pressx ()
  click fielda
  settle ()
  say "x, then a click on A"
  assert latin.identical atext[0..a.len] "" && latin.identical btext[0..b.len] ""
  restart ()
  click fielda
  settle ()
  pointer fieldb scene.PointerDown
  pressx ()
  pointer fieldb scene.PointerUp
  settle ()
  say "A has the keys, then a press on B, x, its release"
  assert latin.identical atext[0..a.len] "" && latin.identical btext[0..b.len] "x"
  restart ()
  click fielda
  pressx ()
  pointer fieldb scene.PointerDown
  settle ()
  say "a click on A, x, a press on B held"
  assert latin.identical atext[0..a.len] "x" && latin.identical btext[0..b.len] ""
  pointer fieldb scene.PointerUp
  settle ()
  restart ()
  click fielda
  settle ()
  for _ in 0..70 { pressx () }
  settle ()
  print "press_clicks: A has the keys, then 70 x: A has " a.len "\n"
  assert a.len == 70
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
  print "press_clicks: a press whose button goes and comes back before its up: " clicks " clicks, held " (std.ui.held != 0) "\n"
  assert clicks == 0 && std.ui.held == 0
}

-- A field of a line longer than it, its caret at the end, so that
-- it is scrolled: one click at its right edge, and then a click at its
-- left edge and one at its right before one description. The field shows
-- the line's last characters, so a click at its right edge lands among
-- them, not near the start as it would without the scroll.
fn scrolledfield = {
  scrollmode = true
  rich = std.ui.Field { }
  for c in LONG {
    richtext[rich.len] = c
    rich.len = rich.len + 1
  }
  ending ()
  std.ui.grab ()
  frame ()
  frame ()
  clickat latinfield RIGHT
  settle ()
  let want = rich.caret
  ending ()
  frame ()
  clickat latinfield LEFT
  clickat latinfield RIGHT
  settle ()
  print "press_clicks: a scrolled field, clicks at its left and right edges: caret " rich.caret ", one click at the right edge " want "\n"
  assert rich.caret == want && want > rich.len - 20 && want < rich.len
  scrollmode = false
  std.ui.letgo ()
}

fn ending = {
  rich.caret = rich.len
  rich.anchor = rich.len
}

const LONG str = "the quick brown fox jumps over the lazy dog, and then it naps all day"
const LEFT f32 = 4
const RIGHT f32 = 110

fn clickat node u32, x f32 = {
  use std.scene std.ui
  ui.handle (encode scene.Pointer { kind = scene.MsgPointer, what = scene.PointerDown, node = node, button = scene.BUTTON_LEFT, x = x, y = 4 })
  ui.handle (encode scene.Pointer { kind = scene.MsgPointer, what = scene.PointerUp, node = node, button = scene.BUTTON_LEFT, x = x, y = 4 })
}

-- Both fields empty, and neither has the keys.
fn restart = {
  std.ui.letgo ()
  a = std.ui.Field { }
  b = std.ui.Field { }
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
  print "press_clicks: rows 10 20 30 40 keyed by value, deletes on rows 0 and 1:"
  for i in 0..rown { print " " rows[i] }
  print "\n"
  assert rown == 2 && rows[0] == 30 && rows[1] == 40
  rowsmode = false
}

-- Descriptions until none is due, at most eight.
fn settle = { for _ in 0..8 { if std.ui.changed then frame () } }

fn say order str = print "press_clicks: " order ": A \"" atext[0..a.len] "\" B \"" btext[0..b.len] "\"\n"

-- A press and a release on a node, as the compositor sends them.
fn click node u32 = {
  pointer node std.scene.PointerDown
  pointer node std.scene.PointerUp
}

fn pointer node u32, what std.scene.PointerAction = by node what false
fn by node u32, what std.scene.PointerAction, written bool = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = node, button = std.scene.BUTTON_LEFT, x = 4, y = 4, flags = (if written then sys.BUTTON_WRITTEN else 0) })

fn pressx = {
  var k = std.scene.Key { kind = std.scene.MsgKey, code = 45, value = std.scene.KeyDown, logical = 120, textsize = 1 }
  k.text[0] = 120
  std.ui.handle (encode k)
}

-- A description of the window, and what it sent worked out: the nodes of
-- the button and the fields are the boxes as wide as each, and a row's
-- press is the box as wide as DELETE at its row's place.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { remove id n _ =>
    use std.scene
    if !remove && n.kind == scene.Box && n.w == f32 WIDTH then button = id
    if !remove && n.kind == scene.Box && n.w == f32 AWIDTH then fielda = id
    if !remove && n.kind == scene.Box && n.w == f32 BWIDTH then fieldb = id
    if !remove && n.kind == scene.Box && n.w == f32 LWIDTH then latinfield = id
    if !remove && n.kind == scene.Box && n.w == f32 DELETE && n.y >= 0 && int n.y / ROWH < 4 then rowpress[int n.y / ROWH] = id
  }
}

const WIDTH u32 = 100
const AWIDTH u32 = 150
const BWIDTH u32 = 160
const LWIDTH u32 = 120
const DELETE u32 = 40
const ROWH int = 24
const INK u64 = 0x3C00000000000000

-- The button, and on a click one more counted; the two fields. Or the
-- rows, each a box keyed by its value with a press that deletes its row
-- and describes the window again, as a click that changes state does.
fn view = {
  use std.ui
  if scrollmode then {
    let _ = ui.field 4 (ref rich) richtext { w = int LWIDTH, h = 24 } INK
    return
  }
  if rowsmode then {
    var gone = -1
    for i in 0..rown {
      ui.key rows[i]
      ui.box { row = true, w = 200, h = ROWH } {
        let p = ui.press 1 { w = int DELETE, h = ROWH } { }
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
  if !hidebutton then { p = ui.press 1 { w = int WIDTH, h = 24 } { } }
  let _ = ui.field 2 (ref a) atext { w = int AWIDTH, h = 24 } INK
  let _ = ui.field 3 (ref b) btext { w = int BWIDTH, h = 24 } INK
  if !p.clicked then return
  clicks = clicks + 1
  if said then print (if p.written then 1 else 0)
  if redescribe then ui.again ()
}
