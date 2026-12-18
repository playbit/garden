-- tests.ui_fields: the kit's side of text fields (std.ui.field, hinted,
-- set, paste, grab and letgo, and std.ui.latin.field) with no
-- compositor. The window is four fields under a button: a line with a
-- clipboard, a plain line, a secret and a field of many lines, each
-- with a record and a text that are the test's own. Keys and the
-- pointer come as the messages a compositor sends, before a
-- description, and what the kit holds of the scene after it is read:
-- every record goes into a scene of the compositor's own store, which
-- must take it. The editing itself is tests.ui_edit's.
--   ./run.sh incognito=1 _build/tests/ui_fields.g.bin
-- run: ui_fields: no field had the keys until a press on one, a press on a button left them where they were, grab gave them and letgo took them, Escape let them go with the keys after it the program's, Tab and Shift-Tab went round the fields described, a field described no more let the keys go to the program, and a chord that is no field's went to no one while a field had them
-- run: ui_fields: marked updates left the source untouched, decided one grapheme in one undo step, underlined two rows, cancelled on Escape and stayed out of a secret
-- run: ui_fields: two Enters before one description were a submit each, the keys after the first waiting for the next; a program that set its text at a submit took four in one frame; a field of many lines broke its line at Enter and submitted at Cmd-Enter, or the other way when it says ENTER
-- run: ui_fields: a copy and a cut gave the program the chord, the key's gesture and the text selected, a cut then taking it out, and a paste the gesture alone; a cut in a field with no clipboard took nothing out; a paste in the field's block went in before the keys after it; one outside any description went into a field without the keys and made the window due; and a secret gave nothing
-- run: ui_fields: a field was a box that takes the pointer and a clip with its row in it, its hint while empty, a caret in the field's colour or a selection only with the keys, each change the fewest puts; a secret was dots and said nothing, in its keyed colour while it had the keys
-- run: ui_fields: a field of many lines was as high as its rows between 40 and 80, wrapped at the room its box left, was laid out anew in the same frame when the box became narrower and for a text as long that its program set or wrote, and scrolled to its caret
-- run: ui_fields: a field of many lines was as high as a key left its rows in that key's frame, six of them were each laid out for their own room, one in a kept block too, and no description was due after; a line was scrolled to its caret in the frame it was first described and in the one its box became wider, and one without the keys was whole in the frame its box held it; a press after a key in one frame waited for the next and was put by the scroll the key left, its description run once more for its field's room, for the program or not at all; and a description run once more for a room gave the program its keys once
-- run: ui_fields: a text the program set or wrote with another version was the one shown and undid nothing, its own selection was shown and brought to graphemes' edges, a length past its array was the array's, a set of too much was refused, and a line was scrolled to the caret its program put and back for a shorter text
-- run: ui_fields: what was typed into a field was undone there, and done again, after another field had the keys and was typed into, and a field that lost the keys ended the step being typed
-- run: ui_fields: a press on a field gave it the keys and put its caret, the pointer moved with the button held selected, a second press in time took a word and a third all, and a press, a move and a release before one description selected the same
-- run: ui_fields: a letter typed into a line of 40 bytes and the window described after it took <n> us, and into a field of many lines that holds 1,000 bytes <n> us, where a description of the window after nothing changed takes <n> us
-- run: ui_fields: a newly mounted five-row field drew its viewport and overscan before measuring its long offscreen paragraph

-- The four fields and their texts; what the first submitted; the
-- program's clipboard and what a clipboard chord gave it.
global a std.ui.Field = std.ui.Field { }

global atext arr 64 byte = arr 64 byte
global b std.ui.Field = std.ui.Field { }
global btext arr 64 byte = arr 64 byte
global c std.ui.Field = std.ui.Field { flags = std.ui.FIELD_SECRET }
global ctext arr 32 byte = arr 32 byte
global n std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }
global ntext arr 1024 byte = arr 1024 byte
global e std.ui.Field = std.ui.Field { }
global etext arr 64 byte = arr 64 byte
global notes arr 5 std.ui.Field = arr 5 std.ui.Field
global pages arr 320 byte = arr 320 byte
global lines buffer 256 byte = buffer 256 byte
global board buffer 64 byte = buffer 64 byte
global kept buffer 64 byte = buffer 64 byte
global heard buffer 1024 byte = buffer 1024 byte

-- What the view does: which field takes the keys at the next
-- description (1 to 4), whether the first field is described, whether
-- the second has a hint, whether a submit sets the text and describes
-- again, and how wide the field of many lines is. Whether five more
-- fields of many lines are described, the last in a kept block, and a
-- line more of its own width; whether the program leaves the keys it
-- read where they are; and whether it asks for one more run of this
-- description (std.ui.again), which the view takes back as it does.
global grabs int = 0

global hide bool = false
global hinting bool
global centered bool = false
global redescribe bool = false
global nwide int = 200
global many bool = false
global extra bool = false
global ewide int = 60
global leaves bool = false
global oncemore bool = false

-- What the view saw: the button's clicks, each field's submits, the
-- keys that were the program's, and the clipboard chords with what
-- each gave.
global clicks int = 0

global submits int = 0
global bsubmits int = 0
global nsubmits int = 0
global read int = 0
global lastread u32 = 0
global clips int = 0
global clipwhat int = 0
global clipgesture u32 = 0
global coord int = 0

const INK u64 = 0x3C00000000000000
const GREY u64 = 0x3C00380038003800
const SHIFT u32 = std.scene.MOD_SHIFT
const META u32 = std.scene.MOD_META
const MS u64 = 1000000
const KEY_A u32 = 97
const KEY_B u32 = 98
const KEY_C u32 = 99
const KEY_D u32 = 100
const KEY_E u32 = 101
const KEY_F u32 = 102
const KEY_V u32 = 118
const KEY_X u32 = 120
const KEY_Z u32 = 122
const KEY_TAB u32 = std.scene.KEY_NAMED + 15

fn main = {
  var name = arr 32 byte
  std.ui.start { kind = std.scene.MsgInfo, w = 400, h = 300 } name
  std.scene.store.make 0
  coord = std.ui.latin.medium ()
  keys ()
  compositions ()
  submitting ()
  clipboard ()
  nodes ()
  grows ()
  rooms ()
  writes ()
  steps ()
  pointer ()
  costs ()
  mounted ()
}

-- The window: the button, then the fields in the order Tab takes them.
-- The keys that are the program's are read and taken out.
fn view = {
  use std.ui
  if oncemore then {
    oncemore = false
    ui.again ()
  }
  let k = ui.keys ()
  if k > 0 then {
    read = read + k
    lastread = ui.keyevents[k - 1].logical
    if !leaves then ui.used k
  }
  let p = ui.press 9 { w = 50, h = 20, color = 9 } { _ => }
  if p.clicked then clicks = clicks + 1
  if !hide then {
    take 1
    var style = ui.Box { w = 150, h = 24, padx = 4, color = 11 }
    if centered then {
      style.h = 64
      style.across = ui.Center
      style.along = ui.Center
    }
    let sent = ui.latin.field 1 (ref a) atext style INK "hint" GREY coord { what gesture text =>
      if what == ui.edit.PASTE then { let _ = ui.paste (ref a) atext board[0..board.len] }
      clipped what gesture text
    }
    if sent then {
      for i in 0..a.len { push lines atext[i] }
      push lines 32
      submits = submits + 1
      if redescribe then {
        let _ = ui.set (ref a) atext ""
      } else {
        a.len = 0
        a.caret = 0
        a.anchor = 0
        a.version = a.version + 1
      }
    }
  }
  take 2
  let second = if hinting then ui.hinted 2 (ref b) btext { w = 160, h = 24, color = 12 } INK "second" GREY else ui.field 2 (ref b) btext { w = 160, h = 24, color = 12 } INK
  if second then bsubmits = bsubmits + 1
  take 3
  let _ = ui.latin.field 3 (ref c) ctext { w = 170, h = 24, color = 13, keyed = 23 } INK "secret" GREY coord { what gesture text =>
    clipped what gesture text
  }
  take 4
  let last = ui.latin.field 4 (ref n) ntext { w = nwide, minh = 40, maxh = 80, padx = 4, pady = 4, color = 14 } INK "" GREY coord { _ _ _ =>
    false
  }
  if last then {
    for i in 0..n.len { push lines ntext[i] }
    push lines 32
    nsubmits = nsubmits + 1
    let _ = ui.set (ref n) ntext ""
  }
  if many then {
    ui.box { row = true, gap = 2 } {
      for i in 0..4 {
        let _ = ui.field (10 + i) (ref notes[i]) pages[i * 64..i * 64 + 64] { w = 70, minh = 24, padx = 4, pady = 4, color = u64 (30 + i) } INK
      }
      ui.memo 20 1 { w = 70 } {
        let _ = ui.field 14 (ref notes[4]) pages[256..320] { w = ui.FILL, minh = 24, padx = 4, pady = 4, color = 34 } INK
      }
    }
  }
  if extra then {
    take 5
    let _ = ui.field 5 (ref e) etext { w = ewide, h = 24, padx = 4, color = 15 } INK
  }
}

-- The field described next takes the keys when it is the i'th.
fn take i int = {
  if grabs != i then return
  std.ui.grab ()
  grabs = 0
}

-- A clipboard chord's call: which, the key's gesture, and the text,
-- which the program's clipboard takes.
fn clipped what int, gesture u32, text str -> bool = {
  clips = clips + 1
  clipwhat = what
  clipgesture = gesture
  trim kept
  for i in 0..text.len { push kept text[i] }
  true
}

-- A description of the window, each record taken by the scene.
fn frame = present { view () }

fn present body (fn) = {
  std.ui.describe { body () }
  std.ui.changes { remove id node payload =>
    if remove then {
      if !std.scene.store.delete 0 id then panic "ui_fields: FAILED: the scene has no node to delete\n"
    } else if std.scene.store.put 0 node payload 0 std.scene.NoReason != std.scene.NoReason then panic "ui_fields: FAILED: the scene refused a record\n"
  }
}

-- Descriptions until none is due, at most eight.
fn settle = { for _ in 0..8 { if std.ui.changed then frame () } }

-- Every field empty, a line's Enter for the plain multi-line field, no
-- field with the keys, the counts at nothing, and the window described.
fn fresh = {
  use std.ui
  let _ = ui.set (ref a) atext ""
  let _ = ui.set (ref b) btext ""
  let _ = ui.set (ref c) ctext ""
  let _ = ui.set (ref n) ntext ""
  n.flags = ui.FIELD_MULTI
  ui.letgo ()
  grabs = 0
  hide = false
  hinting = false
  redescribe = false
  nwide = 200
  many = false
  extra = false
  ewide = 60
  leaves = false
  clicks = 0
  submits = 0
  bsubmits = 0
  nsubmits = 0
  read = 0
  clips = 0
  trim lines
  trim kept
  settle ()
}

-- A key as the compositor sends it, with its modifiers and gesture.
fn key code u32, mods u32 = chord code mods 0

fn chord logical u32, mods u32, gesture u32 = {
  var letter = arr 1 byte
  if mods == 0 && logical >= 32 && logical < 127 then {
    letter[0] = byte logical
    event 0 logical mods gesture letter[0..1]
  } else event 0 logical mods gesture ""
}

fn event physical u32, logical u32, mods u32, gesture u32, text str = {
  var k = std.scene.Key { kind = std.scene.MsgKey, code = physical, value = std.scene.KeyDown, modifiers = mods, gesture = gesture, logical = logical, textsize = u32 text.len }
  for i in 0..text.len { k.text[i] = text[i] }
  std.ui.handle (encode k)
}

-- The keys of s: its letters, digits and spaces.
fn typed s str = { for i in 0..s.len { event 0 (u32 s[i]) 0 0 s[i..i + 1] } }

-- The left button down, moved while held, or up on a node, x units
-- into it, at a time by the pointer's clock.
fn point what std.scene.PointerAction, node u32, x int, time u64 = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = node, button = std.scene.BUTTON_LEFT, x = f32 x, y = 6, time = time })

fn click node u32, x int, time u64 = {
  point std.scene.PointerDown node x time
  point std.scene.PointerUp node x time
}

-- The BOX of colour color that the kit holds as shown, a field's own or
-- the button's; one with no id when there is none.
fn boxof color u64 -> std.scene.Node = {
  use std.ui std.scene
  for id in 1..ui.sent.len {
    if ui.sent[id].live && ui.sent[id].shown && ui.sent[id].n.kind == scene.Box && ui.sent[id].n.color == color then return ui.sent[id].n
  }
  scene.Node { kind = scene.Group }
}

-- Whether the field whose box has colour color has the keys.
fn has color u64 -> bool = {
  let box = boxof color
  box.id != 0 && std.ui.focus != 0 && std.ui.sent[int box.id].owner == std.ui.focus
}

-- The group the kit holds at box's place and of its size: the clip a
-- field's row is in. And the scroll group under node p: the rows of a
-- field of many lines.
fn clipof box std.scene.Node -> std.scene.Node = {
  use std.ui
  for id in 1..ui.sent.len {
    let m = ui.sent[id].n
    if ui.sent[id].live && ui.sent[id].shown && m.kind == std.scene.Group && m.parent == box.parent && m.x == box.x && m.y == box.y && m.w == box.w && m.h == box.h then return m
  }
  panic "ui_fields: FAILED: the kit holds no clip for that box\n"
}

fn scrollof p u32 -> std.scene.Node = {
  use std.ui
  for id in 1..ui.sent.len {
    let m = ui.sent[id].n
    if ui.sent[id].live && ui.sent[id].shown && m.kind == std.scene.Group && m.parent == p && m.flags & std.scene.NODE_SCROLL != 0 then return m
  }
  panic "ui_fields: FAILED: the kit holds no scroll group there\n"
}

-- How many BOX nodes w wide and h high the kit holds under node p, and
-- the first of them: a caret is 1 by 16, a secret's dot 5 by 5.
fn boxes p u32, w f32, h f32 -> int, std.scene.Node = {
  use std.ui std.scene
  var count = 0
  var first = scene.Node { kind = scene.Group }
  for id in 1..ui.sent.len {
    let m = ui.sent[id].n
    if ui.sent[id].live && ui.sent[id].shown && m.kind == scene.Box && m.parent == p && m.w == w && m.h == h then {
      if count == 0 then first = m
      count = count + 1
    }
  }
  count, first
}

-- The selection's box under node p, in the kit's colour for one; one
-- with no id when nothing shows as selected there.
fn selected p u32 -> std.scene.Node = {
  use std.ui std.scene
  for id in 1..ui.sent.len {
    let m = ui.sent[id].n
    if ui.sent[id].live && ui.sent[id].shown && m.kind == scene.Box && m.parent == p && m.color == ui.latin.SELECTED then return m
  }
  scene.Node { kind = scene.Group }
}

-- Whether the glyph runs the kit holds under node p on row r say s in
-- colour ink: what the inspector's tree has of that row. With an empty
-- s, that no run is there.
fn hears p u32, r int, s str, ink u64 -> bool = {
  use std.ui
  trim heard
  var runs = 0
  for id in 1..ui.sent.len {
    let m = ui.sent[id].n
    if ui.sent[id].live && ui.sent[id].shown && m.kind == std.scene.GlyphRun && m.parent == p && (int m.y + 15) / 16 == r then {
      if m.color != ink then return false
      let all = ui.lasttext id
      for i in all.len - int m.saidsize..all.len { push heard all[i] }
      runs = runs + 1
    }
  }
  if s.len == 0 then return runs == 0
  runs > 0 && ui.latin.identical heard[0..heard.len] s
}

-- Whether the first len bytes of t are s.
fn same t view byte, len int, s str -> bool = std.ui.latin.identical t[0..len] s

-- Where a field places position i of a line that says s, in units from
-- the line's start.
fn xof s str, i int -> int = {
  var run = std.text.shape s coord
  std.ui.latin.pixel (std.text.caretx (ref run) i)
}

-- Which field has the keys. None at first: a key is then the
-- program's. A press on a field gives it the keys and a press on
-- anything else leaves them; grab gives them to the field described
-- next and letgo takes them. Escape typed in a field lets them go, and
-- the keys that came after it are the program's in the same frame. Tab
-- gives them to the field described next, the first after the last,
-- and Shift-Tab to the one before, the last before the first; neither
-- is typed. A field that is not described is not in the round, and
-- one that had the keys lets them go: the program reads the next. A
-- chord that is no field's is the program's only while no field has
-- the keys.
fn keys = {
  use std.ui std.scene
  frame ()
  assert ui.focus == 0 && (boxof 11).id != 0 && (boxof 12).id != 0 && (boxof 13).id != 0 && (boxof 14).id != 0
  key KEY_X 0
  settle ()
  assert read == 1 && lastread == KEY_X && a.len == 0 && b.len == 0 && ui.focus == 0
  click (boxof 11).id 4 0
  settle ()
  assert has 11 && !has 12
  key KEY_X 0
  settle ()
  assert read == 1 && same atext a.len "x"
  click (boxof 9).id 4 0
  key KEY_X 0
  settle ()
  assert clicks == 1 && has 11 && same atext a.len "xx"
  click (boxof 12).id 4 0
  key KEY_X 0
  settle ()
  assert has 12 && !has 11 && same btext b.len "x" && same atext a.len "xx"
  grabs = 4
  frame ()
  key KEY_X 0
  settle ()
  assert has 14 && !has 12 && same ntext n.len "x"
  ui.letgo ()
  key KEY_X 0
  settle ()
  assert ui.focus == 0 && read == 2 && n.len == 1
  grabs = 1
  frame ()
  key KEY_X 0
  key ui.KEY_ESC 0
  key KEY_D 0
  frame ()
  assert ui.focus == 0 && same atext a.len "xxx" && read == 3 && lastread == KEY_D
  grabs = 1
  frame ()
  key KEY_TAB 0
  key KEY_X 0
  frame ()
  assert has 12 && same btext b.len "xx" && same atext a.len "xxx" && read == 3
  key KEY_TAB 0
  settle ()
  assert has 23 && (boxof 13).id == 0
  key KEY_TAB 0
  settle ()
  assert has 14 && (boxof 13).id != 0
  key KEY_TAB 0
  key KEY_X 0
  settle ()
  assert has 11 && same atext a.len "xxxx" && n.len == 1
  key KEY_TAB SHIFT
  key KEY_X 0
  settle ()
  assert has 14 && same ntext n.len "xx" && same atext a.len "xxxx"
  key KEY_TAB SHIFT
  settle ()
  assert has 23
  key KEY_TAB SHIFT
  key KEY_TAB SHIFT
  settle ()
  assert has 11
  hide = true
  grabs = 4
  frame ()
  key KEY_TAB 0
  settle ()
  assert has 12
  key KEY_TAB SHIFT
  settle ()
  assert has 14 && read == 3 && n.len == 2 && b.len == 2 && c.len == 0
  hide = false
  grabs = 1
  frame ()
  assert has 11
  hide = true
  frame ()
  assert ui.focus == 0 && !ui.changed
  key KEY_X 0
  settle ()
  assert ui.focus == 0 && read == 4 && lastread == KEY_X
  grabs = 2
  frame ()
  key KEY_F META
  settle ()
  assert has 12 && read == 4 && b.len == 2
  event 16 233 scene.MOD_ALT 0 "é"
  settle ()
  assert same btext b.len "xxé"
  event 21 KEY_Z META 0 ""
  settle ()
  assert same btext b.len "xx"
  event 13 61 (scene.MOD_CTRL | scene.MOD_ALT) 0 "123456789012345678901234567890é"
  settle ()
  assert same btext b.len "xx123456789012345678901234567890é"
  fresh ()
  print "ui_fields: no field had the keys until a press on one, a press on a button left them where they were, grab gave them and letgo took them, Escape let them go with the keys after it the program's, Tab and Shift-Tab went round the fields described, a field described no more let the keys go to the program, and a chord that is no field's went to no one while a field had them\n"
}

-- A letter and Enter.
fn typeline code u32 = {
  key code 0
  key std.ui.KEY_ENTER 0
}

-- A submit is one true. "a", Enter, "b", Enter before one description
-- are two submits, of "a" and then of "b": the field edits up to an
-- Enter, and the keys after it wait for its next description, which
-- the kit asks for. A program that sets the field's text at a submit
-- (std.ui.set) is described again and takes four lines in one frame,
-- the most passes a description has, and the next frame is due. A
-- field of many lines breaks its line at Enter and submits at
-- Cmd-Enter; one that says ENTER submits at Enter and breaks its line
-- at Shift-Enter. Shift-Enter in a line is nothing.
fn submitting = {
  use std.ui
  grabs = 1
  frame ()
  typeline KEY_A
  typeline KEY_B
  frame ()
  assert submits == 1 && same lines lines.len "a " && ui.keyn == 2 && ui.changed && a.len == 0
  frame ()
  assert submits == 2 && same lines lines.len "a b " && ui.keyn == 0 && !ui.changed && a.len == 0
  fresh ()
  redescribe = true
  grabs = 1
  frame ()
  typeline KEY_A
  typeline KEY_B
  typeline KEY_C
  typeline KEY_D
  frame ()
  assert submits == 4 && same lines lines.len "a b c d " && ui.keyn == 0 && ui.changed
  key KEY_E 0
  frame ()
  assert submits == 4 && same atext a.len "e" && ui.keyn == 0 && !ui.changed
  fresh ()
  grabs = 4
  frame ()
  key KEY_A 0
  key ui.KEY_ENTER 0
  key KEY_B 0
  key ui.KEY_ENTER META
  key KEY_C 0
  settle ()
  assert nsubmits == 1 && same lines lines.len "a\nb " && same ntext n.len "c" && has 14
  n.flags = ui.FIELD_MULTI | ui.FIELD_ENTER
  key ui.KEY_ENTER SHIFT
  key KEY_D 0
  key ui.KEY_ENTER 0
  key KEY_E 0
  key ui.KEY_ENTER META
  settle ()
  assert nsubmits == 3 && same lines lines.len "a\nb c\nd e " && n.len == 0
  grabs = 2
  frame ()
  key KEY_X 0
  key ui.KEY_ENTER SHIFT
  frame ()
  assert bsubmits == 0 && same btext b.len "x"
  key ui.KEY_ENTER 0
  frame ()
  assert bsubmits == 1 && same btext b.len "x" && submits == 0
  fresh ()
  print "ui_fields: two Enters before one description were a submit each, the keys after the first waiting for the next; a program that set its text at a submit took four in one frame; a field of many lines broke its line at Enter and submitted at Cmd-Enter, or the other way when it says ENTER\n"
}

-- The clipboard is the program's. Cmd-C and Cmd-X call the field's
-- block with COPY or CUT, the key's gesture and the text selected, and
-- a cut then takes the selection out; with nothing selected they call
-- nothing. Cmd-V calls it with PASTE and the gesture, and what the
-- block pastes (std.ui.paste) goes in at once, before the keys that
-- came after it. A paste outside a description goes into the field
-- named, with the keys or without, and the window is due; one that is
-- no text a field holds is false and changes nothing; a line drops its
-- line feeds and a field of many lines keeps them. A secret's
-- selection is given to no one.
fn clipboard = {
  use std.ui
  let _ = ui.set (ref a) atext "hello world"
  a.anchor = 6
  grabs = 1
  settle ()
  assert has 11 && a.anchor == 6 && a.caret == 11
  chord KEY_C META 77
  settle ()
  assert clips == 1 && clipwhat == ui.edit.COPY && clipgesture == 77 && same kept kept.len "world" && same atext a.len "hello world" && a.anchor == 6
  chord KEY_X META 78
  settle ()
  assert clips == 2 && clipwhat == ui.edit.CUT && clipgesture == 78 && same kept kept.len "world" && same atext a.len "hello " && a.caret == 6 && a.anchor == 6
  chord KEY_C META 80
  chord KEY_X META 81
  settle ()
  assert clips == 2 && same atext a.len "hello "
  for ch in "there" { push board ch }
  chord KEY_V META 79
  key KEY_X 0
  settle ()
  assert clips == 3 && clipwhat == ui.edit.PASTE && clipgesture == 79 && kept.len == 0 && same atext a.len "hello therex" && a.caret == 12
  key KEY_Z META
  key KEY_Z META
  settle ()
  assert same atext a.len "hello "
  ui.changed = false
  assert ui.paste (ref b) btext "p\nq\r" && same btext b.len "pq" && b.caret == 2 && ui.changed && has 11
  settle ()
  assert hears (clipof (boxof 12)).id 0 "pq" INK
  var nul = arr 1 byte
  ui.changed = false
  assert !ui.paste (ref b) btext nul && b.len == 2 && !ui.changed
  assert ui.paste (ref a) atext "!" && same atext a.len "hello !" && a.caret == 7
  assert ui.paste (ref n) ntext "1\n2" && n.len == 3 && ntext[1] == 10
  settle ()
  let _ = ui.set (ref c) ctext "pass"
  grabs = 3
  settle ()
  key KEY_A META
  chord KEY_C META 82
  chord KEY_X META 83
  settle ()
  assert has 23 && c.anchor == 0 && c.caret == 4 && clips == 3 && same ctext c.len "pass"
  chord KEY_V META 84
  settle ()
  assert clips == 4 && clipwhat == ui.edit.PASTE && clipgesture == 84
  let _ = ui.set (ref b) btext "abc"
  grabs = 2
  settle ()
  key KEY_A META
  key KEY_X META
  settle ()
  assert has 12 && same btext b.len "abc" && b.anchor == 0 && b.caret == 3 && clips == 4
  trim board
  fresh ()
  print "ui_fields: a copy and a cut gave the program the chord, the key's gesture and the text selected, a cut then taking it out, and a paste the gesture alone; a cut in a field with no clipboard took nothing out; a paste in the field's block went in before the keys after it; one outside any description went into a field without the keys and made the window due; and a secret gave nothing\n"
}

-- A field's nodes. Its box takes the pointer and hears it move
-- (NODE_INPUT with no NODE_QUIET); a group of its size clips what is in
-- it. Empty, its row says the hint in the hint's colour, and a field
-- with no hint has no row. With the keys it has a caret, a unit wide
-- and a line high at the place of its position, or the selection's
-- box in the kit's colour and no caret; without them neither, and the
-- selection is a caret at its head. A typed character is two puts, the
-- row and the caret, a move one, and nothing none. A secret has a dot
-- a grapheme and no row: nothing of it is said; its box has its keyed
-- colour while it has the keys.
fn nodes = {
  use std.ui
  hinting = true
  frame ()
  let box = boxof 11
  let clip = clipof box
  assert box.w == 150 && box.h == 24 && box.flags == std.scene.NODE_INPUT && clip.id != box.id
  let carets, _ = boxes clip.id 1 16
  assert hears clip.id 0 "hint" GREY && carets == 0 && (selected clip.id).id == 0
  assert hears (clipof (boxof 12)).id 0 "second" GREY && hears (clipof (boxof 13)).id 0 "secret" GREY
  hinting = false
  frame ()
  assert hears (clipof (boxof 12)).id 0 "" INK
  grabs = 1
  frame ()
  let one, caret = boxes clip.id 1 16
  assert one == 1 && caret.x == 4 && hears clip.id 0 "hint" GREY
  assert caret.color == INK
  typed "abc"
  frame ()
  let still, after = boxes clip.id 1 16
  assert still == 1 && after.id == caret.id && after.color == INK && int after.x == 4 + xof "abc" 3 && xof "abc" 3 > 10 && hears clip.id 0 "abc" INK
  typed "d"
  frame ()
  assert ui.puts == 2 && ui.deletes == 0 && hears clip.id 0 "abcd" INK
  key ui.KEY_LEFT 0
  frame ()
  let _, left = boxes clip.id 1 16
  assert ui.puts == 1 && ui.deletes == 0 && int left.x == 4 + xof "abcd" 3
  frame ()
  assert ui.records == 0
  key ui.KEY_LEFT SHIFT
  frame ()
  let none, _ = boxes clip.id 1 16
  let chosen = selected clip.id
  assert none == 0 && chosen.id != 0 && int chosen.x == 4 + xof "abcd" 2 && int chosen.w == xof "abcd" 3 - xof "abcd" 2 && chosen.h == 16 && a.anchor == 3 && a.caret == 2
  ui.letgo ()
  ui.again ()
  frame ()
  let gone, _ = boxes clip.id 1 16
  assert gone == 0 && (selected clip.id).id == 0 && a.anchor == 2 && a.caret == 2 && hears clip.id 0 "abcd" INK
  let _ = ui.set (ref c) ctext "abé"
  frame ()
  let dark = clipof (boxof 13)
  let dots, dot = boxes dark.id 5 5
  assert dots == 3 && dot.radii[0] == 2.5 && dot.color == INK && dot.y == 5 && hears dark.id 0 "" INK
  let bare, _ = boxes dark.id 1 16
  assert bare == 0
  grabs = 3
  frame ()
  let lit = clipof (boxof 23)
  let shown, third = boxes lit.id 1 16
  assert (boxof 13).id == 0 && shown == 1 && third.x == 24 && lit.id == dark.id
  key KEY_A META
  frame ()
  let all = selected lit.id
  assert all.id != 0 && all.x == 0 && all.w == 24
  fresh ()
  print "ui_fields: a field was a box that takes the pointer and a clip with its row in it, its hint while empty, a caret in the field's colour or a selection only with the keys, each change the fewest puts; a secret was dots and said nothing, in its keyed colour while it had the keys\n"
}

-- The rows of field f as the kit keeps them and the room they are
-- laid out for, in units: read by binding it as a description does.
fn rowsof f ref std.ui.Field, t view byte -> int, int = {
  use std.ui.edit
  edit.bind f t coord
  let rows = edit.ed.rows
  let room = edit.ed.room / 64
  edit.unbind f
  rows, room
}

-- A field of many lines is as high as its rows and its padding, within
-- its box's minh and maxh, and its rows are a list that scrolls under
-- its clip. They wrap at the room its box leaves inside its padding,
-- and a description whose layout gives it another room is run once
-- more, so that one frame shows the rows of the new width. A caret
-- that moved is brought into view. A text its program set, or wrote
-- and gave another version, is laid out anew though it is as long as
-- the one before.
fn grows = {
  use std.ui std.scene
  frame ()
  assert (boxof 14).h == 40 && (boxof 14).w == 200
  let _ = ui.set (ref n) ntext "1\n2\n3"
  frame ()
  let rows = scrollof (clipof (boxof 14)).id
  assert (boxof 14).h == 56 && rows.h == 48 && rows.contenth == 48 && hears rows.id 0 "1" INK && hears rows.id 2 "3" INK
  let _ = ui.set (ref n) ntext "1\n2\n3\n4\n5\n6"
  grabs = 4
  frame ()
  let six = scrollof (clipof (boxof 14)).id
  assert (boxof 14).h == 80 && six.h == 72 && six.contenth == 96 && six.id == rows.id && six.scrolly == 0
  key KEY_X 0
  frame ()
  let end = scrollof (clipof (boxof 14)).id
  assert end.scrolly == -24 && hears end.id 5 "6x" INK
  let one, bar = boxes end.id 1 16
  let report = ui.composition.caret ()
  assert one == 1 && report.x == end.x + bar.x && report.y == end.y + end.scrolly + bar.y
  let tx, rx = channel scene.Msg 4
  var window = ui.Window { out = tx, inbox = rx }
  ui.present (ref window)
  let _ = try recv window.inbox
  let initial = try decode scene.Up (try recv window.inbox)
  assert initial.kind == scene.MsgCaret && initial.caret.y == report.y
  ui.changed = false
  ui.handle (encode scene.Scrolled { kind = scene.MsgScrolled, node = end.id, scrollx = 0, scrolly = end.scrolly + 1 })
  let moved = select {
    recv window.inbox msg => (try decode scene.Up (try msg)).caret
    default => scene.Caret { }
  }
  assert !ui.changed && moved.node == report.node && moved.generation == report.generation && moved.x == report.x && moved.y == report.y + 1
  ui.inflight = false
  trim ui.caretout
  ui.toldcaret = None
  key ui.KEY_UP META
  frame ()
  assert (scrollof (clipof (boxof 14)).id).scrolly == 0
  key ui.KEY_ENTER 0
  frame ()
  assert n.len == 13 && ntext[0] == 10 && (scrollof (clipof (boxof 14)).id).contenth == 112
  let _ = ui.set (ref n) ntext "aaaa bbbb cccc dddd eeee ffff gggg hhhh"
  frame ()
  let wide, room = rowsof (ref n) ntext
  assert room == 192 && wide == 2 && (boxof 14).h == 40 && hears (scrollof (clipof (boxof 14)).id).id 0 "aaaa bbbb cccc dddd eeee" INK
  nwide = 80
  ui.again ()
  frame ()
  let narrow, less = rowsof (ref n) ntext
  assert less == 72 && narrow == 4 && (boxof 14).w == 80 && (boxof 14).h == 72 && hears (scrollof (clipof (boxof 14)).id).id 3 "gggg hhhh" INK && !ui.changed
  let _ = ui.set (ref n) ntext "aaaa\nbbbb\ncccc\ndddd\neeee\nffff\ngggg\nhhhh"
  frame ()
  let broken, _ = rowsof (ref n) ntext
  assert n.len == 39 && broken == 8 && (boxof 14).h == 80 && hears (scrollof (clipof (boxof 14)).id).id 0 "aaaa" INK
  for i in 0..n.len { if ntext[i] == 10 then ntext[i] = 32 }
  n.version = n.version + 1
  ui.again ()
  frame ()
  let joined, _ = rowsof (ref n) ntext
  assert joined == 4 && (boxof 14).h == 72 && hears (scrollof (clipof (boxof 14)).id).id 3 "gggg hhhh" INK
  fresh ()
  print "ui_fields: a field of many lines was as high as its rows between 40 and 80, wrapped at the room its box left, was laid out anew in the same frame when the box became narrower and for a text as long that its program set or wrote, and scrolled to its caret\n"
}

-- The room a field is described for is the one the layout gave it, in
-- the description that shows it. A field of many lines that hugs its
-- rows is as high as the keys of a description left them, in that
-- description. More fields of many lines than have their rows kept are
-- each laid out for their own room, one in a kept block too, and the
-- descriptions come to an end. A line first described with the keys
-- and a text wider than its box is scrolled to its caret, and so is
-- one whose box became another width, with the keys or scrolled
-- without them. A press behind a key in one frame waits for the next,
-- whether the description is run once, once more for the field's
-- room, or once more for the program, and is put by the scroll the key
-- left. The description run once more for a room does not give the
-- program the keys it read a second time.
fn rooms = {
  use std.ui
  let _ = ui.set (ref n) ntext "1\n2"
  grabs = 4
  frame ()
  assert (boxof 14).h == 40
  key ui.KEY_ENTER 0
  frame ()
  assert n.len == 4 && (boxof 14).h == 56 && (scrollof (clipof (boxof 14)).id).contenth == 48
  key ui.KEY_BACKSPACE 0
  frame ()
  assert n.len == 3 && (boxof 14).h == 40
  fresh ()
  for i in 0..5 {
    notes[i] = ui.Field { flags = ui.FIELD_MULTI }
    let _ = ui.set (ref notes[i]) pages[i * 64..i * 64 + 64] "aaaa bbbb cccc dddd"
  }
  many = true
  ui.again ()
  frame ()
  assert !ui.changed
  for round in 0..2 {
    for i in 0..5 {
      let rows, room = rowsof (ref notes[i]) pages[i * 64..i * 64 + 64]
      if rows != 4 || room != 62 || (boxof (u64 (30 + i))).h != 72 then {
        print "ui_fields: field " i " of five has " rows " rows for a room of " room " in a box " (int (boxof (u64 (30 + i))).h) " high, round " round "\n"
        panic "ui_fields: FAILED: a field of many lines beside four others was not laid out for its room\n"
      }
    }
    ui.again ()
    frame ()
    assert !ui.changed
  }
  fresh ()
  let _ = ui.set (ref e) etext "aaaa bbbb cccc dddd eeee"
  extra = true
  grabs = 5
  frame ()
  let _, first = boxes (clipof (boxof 15)).id 1 16
  assert has 15 && e.scrollx > 0 && int first.x <= 60 && int first.x >= 50 && !ui.changed
  ewide = 120
  ui.again ()
  frame ()
  let _, wider = boxes (clipof (boxof 15)).id 1 16
  assert (boxof 15).w == 120 && e.scrollx > 0 && int wider.x <= 120 && int wider.x >= 110 && !ui.changed
  ui.letgo ()
  ui.again ()
  settle ()
  assert ui.focus == 0 && e.scrollx > 0
  ewide = 300
  ui.again ()
  frame ()
  assert (boxof 15).w == 300 && e.scrollx == 0 && !ui.changed
  for way in 0..3 {
    fresh ()
    let _ = ui.set (ref n) ntext "0\n1\n2\n3\n4\n5\n6\n7\n8\n9"
    grabs = 4
    settle ()
    key ui.KEY_UP META
    settle ()
    key ui.KEY_DOWN META
    settle ()
    assert n.caret == 19 && (scrollof (clipof (boxof 14)).id).scrolly < 0
    key ui.KEY_UP META
    click (boxof 14).id 20 (u64 (5000 + 2000 * way) * MS)
    if way == 1 then nwide = 180
    oncemore = way == 2
    frame ()
    assert n.caret == 0 && ui.changed
    settle ()
    assert n.caret == 1 && n.anchor == 1 && (scrollof (clipof (boxof 14)).id).scrolly == 0 && (boxof 14).w == f32 nwide
  }
  fresh ()
  leaves = true
  key KEY_A 0
  nwide = 80
  frame ()
  assert read == 1 && (boxof 14).w == 80
  fresh ()
  print "ui_fields: a field of many lines was as high as a key left its rows in that key's frame, six of them were each laid out for their own room, one in a kept block too, and no description was due after; a line was scrolled to its caret in the frame it was first described and in the one its box became wider, and one without the keys was whole in the frame its box held it; a press after a key in one frame waited for the next and was put by the scroll the key left, its description run once more for its field's room, for the program or not at all; and a description run once more for a room gave the program its keys once\n"
}

-- The program's own writes between descriptions. A text it set
-- (std.ui.set) is the one shown, its caret at the end, and the window
-- is due; so is one written in place and given another version, and
-- neither has a step that undoes. A selection the program wrote is
-- shown while the field has the keys, and a place it named inside a
-- grapheme is the next edge when the description has read it. A
-- length past the array is the array's. A set of more than the array
-- holds is false and nothing changed. A line longer than its box is
-- scrolled to a caret the program put, and back when the program wrote
-- a shorter text, with the keys and without them.
fn writes = {
  use std.ui
  grabs = 1
  frame ()
  typed "ab"
  settle ()
  ui.changed = false
  assert ui.set (ref a) atext "abc" && ui.changed && a.caret == 3 && a.anchor == 3
  frame ()
  let clip = clipof (boxof 11)
  let _, caret = boxes clip.id 1 16
  assert hears clip.id 0 "abc" INK && int caret.x == 4 + xof "abc" 3
  key KEY_Z META
  frame ()
  assert same atext a.len "abc"
  typed "d"
  frame ()
  for i in 0..a.len { atext[i] = atext[i] - 32 }
  a.version = a.version + 1
  ui.again ()
  frame ()
  assert hears clip.id 0 "ABCD" INK
  key KEY_Z META
  frame ()
  assert same atext a.len "ABCD" && hears clip.id 0 "ABCD" INK
  a.anchor = 0
  a.caret = 4
  ui.again ()
  frame ()
  let chosen = selected clip.id
  let carets, _ = boxes clip.id 1 16
  assert chosen.id != 0 && chosen.x == 4 && int chosen.w == xof "ABCD" 4 && carets == 0 && a.anchor == 0 && a.caret == 4
  let _ = ui.set (ref a) atext "aé👍🏽"
  a.caret = 2
  a.anchor = 7
  frame ()
  assert a.caret == 3 && a.anchor == 11 && a.len == 11
  for i in 0..64 { atext[i] = 97 }
  a.len = 1000
  a.caret = 2000
  a.anchor = 0
  a.version = a.version + 1
  ui.again ()
  frame ()
  assert a.len == 64 && a.caret == 64 && a.anchor == 0
  trim heard
  for _ in 0..65 { push heard 97 }
  let was = a.version
  assert !ui.set (ref a) atext heard[0..65] && a.len == 64 && a.version == was && ui.set (ref a) atext heard[0..64] && a.len == 64 && a.caret == 64
  frame ()
  let wide = 4 + xof heard[0..64] 64
  let _, end = boxes clip.id 1 16
  assert wide > 150 && a.scrollx > 0 && int end.x <= 150 && int end.x >= 140
  a.len = 2
  a.caret = 2
  a.anchor = 2
  a.version = a.version + 1
  ui.again ()
  frame ()
  let _, back = boxes clip.id 1 16
  assert a.scrollx == 0 && int back.x == 4 + xof "aa" 2
  assert ui.set (ref a) atext heard[0..64]
  frame ()
  frame ()
  ui.letgo ()
  ui.again ()
  frame ()
  let none, _ = boxes clip.id 1 16
  assert a.scrollx > 0 && none == 0
  a.len = 3
  a.caret = 3
  a.anchor = 3
  a.version = a.version + 1
  ui.again ()
  frame ()
  assert a.scrollx == 0 && hears clip.id 0 "aaa" INK
  fresh ()
  print "ui_fields: a text the program set or wrote with another version was the one shown and undid nothing, its own selection was shown and brought to graphemes' edges, a length past its array was the array's, a set of too much was refused, and a line was scrolled to the caret its program put and back for a shorter text\n"
}

-- The steps that undo outlive the keys. What was typed into one field
-- is undone there, and done again, after another field had the keys
-- and was typed into, and that field's own steps are its own. A field
-- that lost the keys ends the step being typed: what is typed when it
-- has them again is another step.
fn steps = {
  grabs = 1
  frame ()
  typed "ab"
  settle ()
  grabs = 2
  frame ()
  typed "cd"
  settle ()
  grabs = 1
  frame ()
  typed "ef"
  settle ()
  assert has 11 && same atext a.len "abef" && same btext b.len "cd"
  key KEY_Z META
  settle ()
  assert same atext a.len "ab" && a.caret == 2 && same btext b.len "cd"
  key KEY_Z META
  settle ()
  assert a.len == 0 && same btext b.len "cd"
  key KEY_Z META
  key KEY_Z (META | SHIFT)
  settle ()
  assert same atext a.len "ab" && same btext b.len "cd"
  grabs = 2
  frame ()
  key KEY_Z META
  settle ()
  assert b.len == 0 && same atext a.len "ab"
  key KEY_Z (META | SHIFT)
  settle ()
  assert same btext b.len "cd" && same atext a.len "ab"
  typed "gh"
  settle ()
  std.ui.letgo ()
  std.ui.again ()
  frame ()
  grabs = 2
  frame ()
  typed "ij"
  settle ()
  assert same btext b.len "cdghij"
  key KEY_Z META
  settle ()
  assert same btext b.len "cdgh"
  fresh ()
  print "ui_fields: what was typed into a field was undone there, and done again, after another field had the keys and was typed into, and a field that lost the keys ended the step being typed\n"
}

-- The pointer on a field. The button down on it gives it the keys
-- and puts its caret at the edge nearest; the pointer moved with the
-- button held selects from there. A second press within CLICKTIME, on
-- the same field and near the first, takes the word, and a third all;
-- one later, or further off, is a first. A press, a move and the
-- release that come before one description select as they do a
-- description each: the field has the press before the drag.
fn pointer = {
  use std.ui std.scene
  let _ = ui.set (ref a) atext "hello world"
  let _ = ui.set (ref b) btext "one two"
  settle ()
  let box = (boxof 11).id
  let said = "hello world"
  point scene.PointerDown box (4 + xof said 2 + 1) 0
  frame ()
  assert has 11 && ui.held != 0 && a.caret == 2 && a.anchor == 2 && ui.edit.dragging == 1
  point scene.PointerMove box (4 + xof said 7 + 1) 0
  frame ()
  assert a.anchor == 2 && a.caret == 7 && ui.held != 0
  point scene.PointerMove box (4 + xof said 1) 0
  frame ()
  assert a.anchor == 2 && a.caret == 1
  point scene.PointerUp box (4 + xof said 1) 0
  frame ()
  assert a.anchor == 2 && a.caret == 1 && ui.held == 0 && ui.edit.dragging == 0 && has 11
  point scene.PointerMove box (4 + xof said 9) 0
  settle ()
  assert a.anchor == 2 && a.caret == 1
  let w = 4 + xof said 8
  click box w (1000 * MS)
  settle ()
  assert a.anchor == 8 && a.caret == 8
  click box (w + 2) (1100 * MS)
  settle ()
  assert a.anchor == 6 && a.caret == 11
  click box w (1200 * MS)
  settle ()
  assert a.anchor == 0 && a.caret == 11
  click box w (1300 * MS)
  settle ()
  assert a.anchor == 0 && a.caret == 11
  click box w (1900 * MS)
  settle ()
  assert a.anchor == 8 && a.caret == 8
  click box (w - 10) (2000 * MS)
  settle ()
  assert a.anchor == a.caret && a.caret < 8
  click box (w - 10) (2100 * MS)
  click (boxof 12).id (w - 10) (2200 * MS)
  settle ()
  let left, _ = boxes (clipof (boxof 11)).id 1 16
  let there, _ = boxes (clipof (boxof 12)).id 1 16
  assert has 12 && b.anchor == b.caret && a.anchor == a.caret && left == 0 && (selected (clipof (boxof 11)).id).id == 0 && there == 1
  point scene.PointerDown box (4 + xof said 2 + 1) (5000 * MS)
  point scene.PointerMove box (4 + xof said 7 + 1) (5000 * MS)
  point scene.PointerUp box (4 + xof said 7 + 1) (5000 * MS)
  settle ()
  assert has 11 && a.anchor == 2 && a.caret == 7 && ui.held == 0 && ui.edit.dragging == 0
  let clip = clipof (boxof 11)
  let chosen = selected clip.id
  assert chosen.id != 0 && int chosen.x == 4 + xof said 2 && int chosen.w == xof said 7 - xof said 2
  fresh ()
  print "ui_fields: a press on a field gave it the keys and put its caret, the pointer moved with the button held selected, a second press in time took a word and a third all, and a press, a move and a release before one description selected the same\n"
}

-- The nanoseconds a letter typed into the field that has the keys
-- takes with the descriptions it asks for, the least of eight, each
-- letter taken out again.
fn keytime -> int = {
  var least = 0
  for i in 0..8 {
    let t0 = cpuTicks ()
    key KEY_A 0
    settle ()
    let ns = (cpuTicks () - t0) * 1000000000 / cpuHz ()
    key std.ui.edit.KEY_BACKSPACE 0
    settle ()
    if i == 0 || ns < least then least = ns
  }
  least
}

-- What a key costs: the kit's edit and the window's description after
-- it, the scene taking the records (frame). The line is shaped anew
-- whole, and of the field of many lines the paragraph typed into.
fn costs = {
  fresh ()
  assert std.ui.set (ref a) atext "0123456789012345678901234567890123456789"
  var long = arr 1000 byte
  for i in 0..1000 {
    long[i] = byte (97 + i % 7)
    if i % 8 == 7 then long[i] = 32
    if i % 80 == 79 then long[i] = 10
  }
  assert std.ui.set (ref n) ntext long[0..999]
  grabs = 1
  settle ()
  let line = keytime ()
  assert a.len == 40 && a.caret == 40
  grabs = 4
  frame ()
  let many = keytime ()
  assert n.len == 999 && n.caret == 999
  var idle = 0
  for i in 0..8 {
    let t0 = cpuTicks ()
    frame ()
    let ns = (cpuTicks () - t0) * 1000000000 / cpuHz ()
    if i == 0 || ns < idle then idle = ns
  }
  fresh ()
  print "ui_fields: a letter typed into a line of 40 bytes and the window described after it took " (line / 1000) " us, and into a field of many lines that holds 1,000 bytes " (many / 1000) " us, where a description of the window after nothing changed takes " (idle / 1000) " us\n"
}

-- The first description of a populated field, before it has a scene node.
-- The last paragraph starts below the list's overscan.
-- The first narrow-glyph paragraph predicts too few rows for the
-- four wide-glyph paragraphs. The first present must reach the bottom.
fn mounted = {
  use std.ui std.ui.edit
  var text = arr 65536 byte
  for i in 0..text.len {
    text[i] = if i < 800 && i % 80 == 79 then 10 else if i % 8 == 7 then 32 else 97
  }
  var f = ui.Field { flags = ui.FIELD_MULTI, len = text.len }
  ui.winh = 800
  present { let _ = ui.field 987 (ref f) text { w = 400, h = 80, color = 987 } INK }
  let cache = edit.laid[edit.ed.slot]
  assert cache.id == f.id && cache.pending > 0 && cache.measuredbytes > 0 && cache.measuredbytes <= 790
  assert ui.nlists == 1 && ui.lists[0].last == 14
  let group = scrollof (clipof (boxof 987)).id
  let first = edit.rows[0]
  assert hears group.id 0 text[int first.start..int first.end] INK
  var growing = ui.Field { flags = ui.FIELD_MULTI, len = 4500 }
  for i in 0..4500 { text[i] = if i % 900 == 899 then 10 else 97 }
  present { let _ = ui.field 988 (ref growing) text { w = 240, maxh = 480, color = 988 } INK }
  let tall = scrollof (clipof (boxof 988)).id
  let bottom = edit.rows[29]
  assert tall.h == 480 && hears tall.id 29 text[int bottom.start..int bottom.end] INK
  present { }
  present { let _ = ui.field 988 (ref growing) text { w = 240, h = 80, color = 988 } INK }
  present { }
  present { let _ = ui.field 988 (ref growing) text { w = 240, h = 480, color = 988 } INK }
  assert hears (scrollof (clipof (boxof 988)).id).id 29 text[int bottom.start..int bottom.end] INK
  for i in 0..4604 { text[i] = if i < 1800 then 105 else if (i - 1800) % 701 == 0 then 10 else 87 }
  var mixed = ui.Field { flags = ui.FIELD_MULTI, len = 4604 }
  ui.winh = 1440
  present { let _ = ui.field 990 (ref mixed) text { w = 240, maxh = 1440, color = 990 } INK }
  let mixedbox = scrollof (clipof (boxof 990)).id
  let mixedrow = edit.rows[89]
  assert mixedbox.h == 1440 && !mixedrow.pending && hears mixedbox.id 89 text[int mixedrow.start..int mixedrow.end] INK
  present {
    let _ = ui.field 990 (ref mixed) text { w = 240, minh = 480, maxh = 80, color = 990 } INK
  }
  let minimum = scrollof (clipof (boxof 990)).id
  let lowrow = edit.rows[29]
  assert minimum.h == 480 && hears minimum.id 29 text[int lowrow.start..int lowrow.end] INK
  var hugging = ui.Field { flags = ui.FIELD_MULTI, len = 4500 }
  present { let _ = ui.field 989 (ref hugging) text { maxw = 240, h = 80, color = 989 } INK }
  let hug = boxof 989
  let one = edit.rows[0]
  assert hug.w > 0 && hug.w <= 240 && hears (scrollof (clipof hug).id).id 0 text[int one.start..int one.end] INK
  print "ui_fields: a newly mounted five-row field drew its viewport and overscan before measuring its long offscreen paragraph\n"
}

-- Exercise the same message and frame paths as a remote input method.
fn compose action std.scene.MarkAction, text str, start u32, end u32, before u32 = {
  let report = std.ui.composition.caret ()
  var m = std.scene.Composition { kind = std.scene.MsgComposition, node = report.node, generation = report.generation, action = action, start = start, end = end, before = before, textsize = u32 text.len }
  for i in 0..text.len { m.text[i] = text[i] }
  std.ui.handle (encode m)
  frame ()
}

fn compositions = {
  use std.ui std.ui.composition std.scene
  fresh ()
  assert ui.set (ref a) atext "a👩‍🚀"
  grabs = 1
  frame ()
  let report = composition.caret ()
  assert report.node == (boxof 11).id && report.field == scene.TextInput
  let clip = (clipof (boxof 11)).id
  compose scene.Mark "e" 1 1 1
  assert same atext a.len "a👩‍🚀" && hears clip 0 "ae" INK
  let under, bar = boxes clip (f32 (xof "ae" 2 - xof "ae" 1)) 1
  assert under == 1 && int bar.x == 4 + xof "ae" 1
  compose scene.Mark "ee" 0 2 0
  assert same atext a.len "a👩‍🚀" && hears clip 0 "aee" INK && (selected clip).id != 0
  compose scene.Mark "é" 2 2 0
  assert same atext a.len "a👩‍🚀" && hears clip 0 "aé" INK
  compose scene.Decide "é" 0 0 0
  assert same atext a.len "aé"
  key KEY_Z META
  frame ()
  assert same atext a.len "a👩‍🚀"
  a.anchor = a.len
  a.caret = a.len
  compose scene.Mark "x" 1 1 1
  key ui.KEY_ESC 0
  frame ()
  assert has 11 && same atext a.len "a👩‍🚀" && hears clip 0 "a👩‍🚀" INK
  assert ui.set (ref a) atext "abcd"
  a.caret = 1
  a.anchor = 1
  centered = true
  frame ()
  compose scene.Mark "XX" 2 2 0
  let _, shownhead = boxes clip 1 16
  let startx = int shownhead.x - xof "aXXbcd" 3
  assert startx > 4
  click (boxof 11).id (startx + xof "aXXbcd" 5) (3000 * MS)
  settle ()
  assert same atext a.len "abcd" && a.caret == 3 && a.anchor == 3 && composition.owner == 0
  centered = false
  compose scene.Decide "Q\r\nW" 0 0 2
  assert same atext a.len "aQWd"
  key KEY_Z META
  frame ()
  assert same atext a.len "abcd" && a.caret == 3 && a.anchor == 3
  compose scene.Mark "o" 1 1 1
  compose scene.Mark "ö" 2 2 0
  let beforewrite = composition.caret ()
  assert ui.set (ref a) atext "new👩‍🚀"
  frame ()
  let afterwrite = composition.caret ()
  assert same atext a.len "new👩‍🚀" && hears clip 0 "newö" INK && afterwrite.generation == beforewrite.generation
  compose scene.Decide "ö" 0 0 0
  assert same atext a.len "newö"
  key KEY_Z META
  frame ()
  assert same atext a.len "new👩‍🚀"
  compose scene.Mark "z" 1 1 0
  assert ui.set (ref a) atext "second"
  a.anchor = 1
  a.caret = 4
  frame ()
  assert hears clip 0 "sznd" INK && same atext a.len "second"
  compose scene.CancelMark "" 0 0 0
  assert hears clip 0 "second" INK && same atext a.len "second"
  assert ui.set (ref n) ntext "one\nTAIL"
  n.caret = 3
  n.anchor = 3
  grabs = 4
  frame ()
  compose scene.Mark "X\nY" 3 3 1
  assert same ntext n.len "one\nTAIL" && same composition.bytes composition.preview.len "onX\nY\nTAIL"
  let multi = composition.caret ()
  assert multi.field == scene.MultiInput && multi.y == 20
  var bars = 0
  for i in 0..ui.count { if ui.els[i].markw > 0 then bars = bars + 1 }
  assert bars == 2 && composition.source 6 == 4
  compose scene.CancelMark "" 0 0 0
  assert same ntext n.len "one\nTAIL" && composition.owner == 0
  assert ui.set (ref n) ntext "abc"
  n.caret = 0
  n.anchor = 0
  frame ()
  compose scene.Mark "\n\n\n\n\n\n\n\n\n\n" 10 10 0
  let lastrow = composition.caret ()
  let fieldbox = boxof 14
  assert (scrollof (clipof fieldbox).id).scrolly < 0
  var press = scene.Pointer { kind = scene.MsgPointer, what = scene.PointerDown, node = fieldbox.id, button = scene.BUTTON_LEFT, x = lastrow.x + f32 (xof "abc" 3) + 1, y = lastrow.y + 4, time = 4000 * MS }
  ui.handle (encode press)
  press.what = scene.PointerUp
  ui.handle (encode press)
  settle ()
  assert same ntext n.len "abc" && n.caret == 3 && n.anchor == 3 && composition.owner == 0
  grabs = 3
  frame ()
  assert (composition.caret ()).field == scene.SecretInput
  compose scene.Mark "never" 0 0 0
  compose scene.Decide "never" 0 0 0
  assert c.len == 0 && composition.owner == 0
  centered = true
  grabs = 1
  assert ui.set (ref a) atext "abc"
  frame ()
  let one, centeredbar = boxes clip 1 16
  let aligned = composition.caret ()
  assert one == 1 && centeredbar.x > 4 + f32 (xof "abc" 3) && centeredbar.y == 24
  assert aligned.x == centeredbar.x && aligned.y == centeredbar.y
  compose scene.Mark "xy" 0 2 0
  let selection = selected clip
  let head = composition.caret ()
  assert selection.id != 0 && head.x == selection.x + selection.w && head.y == selection.y
  compose scene.CancelMark "" 0 0 0
  assert ui.set (ref a) atext "WWWWWWWWWWWWWWWWWWWWWWWW"
  frame ()
  let visible, right = boxes clip 1 16
  let scrolled = composition.caret ()
  assert a.scrollx > 0 && visible == 1 && scrolled.x == right.x && scrolled.y == right.y
  centered = false
  fresh ()
  print "ui_fields: marked updates left the source untouched, decided one grapheme in one undo step, underlined two rows, cancelled on Escape and stayed out of a secret\n"
}
