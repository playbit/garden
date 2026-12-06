-- tests.pressclicks: a click on a std.ui.press is one clicked, however
-- many come before one description. Three presses and releases on a
-- button, as POINTER messages before one description, are three clicks:
-- each press reads one, and the ones after it wait for the next
-- description, run again or at the next frame. A program that describes
-- again on a click takes all three in one frame; one that does not takes
-- one a frame, and the kit asks for the next while clicks wait. No
-- compositor:
-- ./run.sh incognito=1 _build/tests/pressclicks.g.bin
-- run: pressclicks: next frame: 1 click, due true
-- run: pressclicks: next frame: 2 clicks, due true
-- run: pressclicks: next frame: 3 clicks, due false
-- run: pressclicks: described again: 3 clicks, due false

global button u32
global clicks int
global redescribe bool

fn main = {
  use std.ui
  var name = arr 32 byte
  ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 400, h = 100 } name name
  frame ()
  assert button != 0
  for _ in 0..3 { click () }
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
  for _ in 0..3 { click () }
  frame ()
  print "pressclicks: described again: " clicks " clicks, due " ui.changed "\n"
  assert clicks == 3 && !ui.changed
}

-- A press and a release on the button, as the compositor sends them.
fn click = {
  pointer std.scene.PointerDown
  pointer std.scene.PointerUp
}

fn pointer what std.scene.PointerAction = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = button, button = std.scene.BUTTON_LEFT, x = 4, y = 4 })

-- A description of the window, one button, and what it sent worked out:
-- the button's node is the RECT as wide as it.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { remove id n _ =>
    if !remove && n.kind == std.scene.Rect && n.w == WIDTH then button = id
  }
}

const WIDTH u32 = 100

-- The button, and on a click one more counted.
fn view = {
  use std.ui
  let p = ui.press 1 ui.Box { w = int WIDTH, h = 24 }
  ui.close ()
  if !p.clicked then return
  clicks = clicks + 1
  if redescribe then ui.again ()
}
