-- tests.fieldenter: an Enter ends a field's line (std.ui.edit and
-- std.ui.latin.edit). "a", Enter, "b", Enter, come as KEY messages before
-- one description, are two submits, of "a" and then of "b", in each of the
-- kit's fields: the field edits up to an Enter and is true there, and the
-- keys after it wait for its next description. A program that describes
-- again on a submit takes four lines in one frame, the most passes a
-- description has, and the next frame is due to show the fourth; one that
-- does not takes the second line at the next frame, which the kit asks
-- for. No compositor:
-- ./run.sh incognito=1 _build/tests/fieldenter.g.bin
-- run: fieldenter: std.ui.field, next frame: 1 submit "a ", 2 keys wait
-- run: fieldenter: std.ui.field, next frame: 2 submits "a b "
-- run: fieldenter: std.ui.field, described again: 4 submits "a b c d ", due true
-- run: fieldenter: std.ui.field, then "e" in the field, due false
-- run: fieldenter: std.ui.latin.field ... the same four lines

global plain std.ui.Field
global rich std.ui.latin.Field
global richmode bool
global redescribe bool
global lines buffer byte
global submits int

const KEY_A u32 = 30
const KEY_B u32 = 48
const KEY_C u32 = 46
const KEY_D u32 = 32
const KEY_E u32 = 18

fn main = {
  var name = arr 32 byte
  std.ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 400, h = 100 } name name
  check "std.ui.field"
  richmode = true
  check "std.ui.latin.field"
}

-- The cases, for the field richmode picks. grab gives it the keys
-- as a press on it would.
fn check name str = {
  use std.ui
  ui.grab ()
  restart ()
  typeline KEY_A
  typeline KEY_B
  frame ()
  print "fieldenter: " name ", next frame: " submits " submit \"" lines[0..lines.len] "\", " ui.keyn " keys wait\n"
  assert submits == 1 && ui.latin.identical lines[0..lines.len] "a " && ui.keyn == 2 && ui.changed
  frame ()
  print "fieldenter: " name ", next frame: " submits " submits \"" lines[0..lines.len] "\"\n"
  assert submits == 2 && ui.latin.identical lines[0..lines.len] "a b " && ui.keyn == 0 && !ui.changed
  restart ()
  redescribe = true
  typeline KEY_A
  typeline KEY_B
  typeline KEY_C
  typeline KEY_D
  frame ()
  print "fieldenter: " name ", described again: " submits " submits \"" lines[0..lines.len] "\", due " ui.changed "\n"
  assert submits == 4 && ui.latin.identical lines[0..lines.len] "a b c d " && ui.keyn == 0 && ui.changed
  key KEY_E
  frame ()
  let left = if richmode then rich.text[0..rich.len] else plain.text[0..plain.len]
  print "fieldenter: " name ", then \"" left "\" in the field, due " ui.changed "\n"
  assert submits == 4 && ui.latin.identical left "e" && ui.keyn == 0 && !ui.changed
}

fn restart = {
  plain = std.ui.Field { }
  rich = std.ui.latin.Field { }
  redescribe = false
  lines = buffer byte
  submits = 0
}

-- A letter and Enter, as the compositor sends them, before a description.
fn typeline code u32 = {
  key code
  key std.ui.KEY_ENTER
}

fn key code u32 = std.ui.handle (encode std.scene.Key { kind = std.scene.MsgKey, code = code, value = std.scene.KeyDown })

-- A description of the window, one field, and what it sent worked out.
fn frame = {
  std.ui.describe { view () }
  std.ui.changes { _ _ _ _ => }
}

-- The field, and on a submit its line kept and the field emptied.
fn view = {
  use std.ui
  let b = ui.Box { w = 200, h = 24 }
  let submit = if richmode then ui.latin.field 2 (ref rich) b 0x3C00000000000000 "" 0 0 { _ => } else ui.field 1 (ref plain) b 0x3C00000000000000
  if !submit then return
  if richmode then keep rich.text[0..rich.len] else keep plain.text[0..plain.len]
  plain = ui.Field { }
  rich = ui.latin.Field { }
  if redescribe then ui.again ()
}

fn keep line str = {
  for c in line { push lines c }
  push lines 32
  submits = submits + 1
}
