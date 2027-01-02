-- tests.ui_edit: the editing of the kit's text fields (std.ui.edit) with
-- no description and no compositor. A field's record and its text are
-- the test's own, as they are a program's: each case writes them, binds
-- the field as std.ui.latin.field does, hands it keys, presses and
-- pastes, and reads the text, the selection and the rows it is left
-- with. A field of one line, a secret and a field of many lines, held
-- to what std.ui.edit's comments say. The kit's side is tests.ui_fields.
--   ./run.sh incognito=1 _build/tests/ui_edit.g.bin
-- run: ui_edit: a line's keys moved its caret by graphemes, by words and to its ends, Shift moved the head alone, a move with a selection went to its end on that side, and each key came to what the table says
-- run: ui_edit: Backspace and Delete took the selection, whatever was held with them, else a grapheme, a word or the row to its edge, a typed character took the selection's place, and what a shorter text left was erased
-- run: ui_edit: a base and its mark, an emoji with its modifier, a family of three and a flag were each one step of the caret and one deletion, a place inside one or inside a character's bytes went to its end, and Inter's arrow kept the place between its two characters
-- run: ui_edit: words were letters and digits with an apostrophe or a full stop between them, past ASCII too, an emoji was none, and a place in no word was its one grapheme
-- run: ui_edit: a text as long as its array took no more, typed or pasted, but what fit to a code point; a paste lost its line ends in a line; and controls, separators and what is no UTF-8 were no text
-- run: ui_edit: typing was a step a word and its spaces and a step after a pause, a deletion, a paste and what was typed over a selection each one, redo did again what was undone until an edit, a refused paste kept what could be done again, and a key from before the last one was a step
-- run: ui_edit: an undo in one field took out its own last step and a redo did it again after another field was typed in, typing in one, the other and the first was a step each, and a 65th step took the place of the other field's oldest
-- run: ui_edit: a text the program set, or wrote and gave another version, had no step that undoes and its rows laid out anew, its old steps going at the next edit; a set past the array was refused; a line with a line feed its program wrote stayed one row through an edit, and each edit and undo was counted, a move not; and an undo after a write that said nothing ended no program
-- run: ui_edit: a secret was one word, at a second press past its dots too whatever it begins with, placed by its dots, not copied or cut, and kept no step, and another field's steps stayed that field's
-- run: ui_edit: a press put the caret at the nearest edge, its second took a word and its third all, a drag selected from the press by each, and a drag ended at a text its program wrote and where the text became another and was no other field's
-- run: ui_edit: a line longer than its room scrolled to keep its head in view and no further
-- run: ui_edit: a field of many lines wrapped at its room, went up and down at one x, broke its line or submitted at Enter as it says, kept a caret at the end of a row cut inside a word, took a press by its rows, and said each row's part of a selection
-- run: ui_edit: a row that ended at several spaces left out those past its edge, with no row of spaces after it and no word that fit moved down, and the row's end and Ctrl-K never went back from a caret among them
-- run: ui_edit: 1049575 line feeds were 1048576 rows, the last with the rest, through an edit, and one undo brought all of them back; five fields of many lines were each laid out for their own text and, the fifth having taken the first's rows, for their own room, and a room that changed laid one out anew
-- run: ui_edit: first view <us> us, 553 paragraph bytes, 16 deferred frames; 1639 rows agree with full layout in <us> us
-- run: ui_edit: a key took the engine <n> ns in a line of 40 bytes, <n> us in the last of 819 paragraphs of 80 bytes and <n> us in the middle one, each less than an eighth of the <n> ms that laying out all of them took; in one paragraph of as many it took <n> ms
-- run: ui_edit: scrolling into pending rows and measuring above them preserved the anchor and its fractional offset; the view at the end had the exact last row
-- run: ui_edit: 3000000 bytes opened in <us> us and settled in <n> frames, the slowest <us> us, as a full layout of <n> ms had them; its end came into view in <us> us; a letter took <n> us at the start and <n> us at the end, and one undo brought all of it back in <us> us; a paragraph of 200000 bytes had no short row, and no piece of one ended inside an emoji
-- run: ui_edit: four large fields finished their slices with a fifth visible and editable
-- run: ui_edit: resetting a scrolled field kept its top byte, copy left it still, a captured drag hit its exact row, and a near-bottom view kept its offset

-- A line and its text, and another; a line whose array is eight
-- bytes; a secret; a field of many lines, and four more; text longer
-- than any field holds.
global line std.ui.Field = std.ui.Field { }

global text arr 256 byte = arr 256 byte
global other std.ui.Field = std.ui.Field { }
global more arr 256 byte = arr 256 byte
global short std.ui.Field = std.ui.Field { }
global tight arr 8 byte = arr 8 byte
global secret std.ui.Field = std.ui.Field { flags = std.ui.FIELD_SECRET }
global dots arr 32 byte = arr 32 byte
global note std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }
global page arr 8192 byte = arr 8192 byte
global notes arr 4 std.ui.Field = arr 4 std.ui.Field
global pages arr 1024 byte = arr 1024 byte
global huge arr 65537 byte = arr 65537 byte
global tome std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }

-- The weight the fields are shaped at.
global coord int = 0

const SHIFT u32 = std.scene.MOD_SHIFT
const CTRL u32 = std.scene.MOD_CTRL
const ALT u32 = std.scene.MOD_ALT
const META u32 = std.scene.MOD_META
const MS u64 = 1000000

fn main = {
  std.ui.start { kind = std.scene.MsgInfo, w = 400, h = 300 }
  coord = std.ui.latin.medium ()
  moves ()
  deletes ()
  graphemes ()
  words ()
  limits ()
  undoes ()
  shared ()
  written ()
  secrets ()
  presses ()
  scrolls ()
  lines ()
  spaces ()
  linebreak ()
  separators ()
  largeseparators ()
  manyrows ()
  costs ()
  slices ()
  large ()
  crowded ()
  positions ()
}

-- Field f's text is s, written as a program writes its own, with
-- another version and the caret at its end; and f is the field worked
-- on.
fn begin f ref std.ui.Field, t view byte, s str = {
  for i in 0..s.len { t[i] = s[i] }
  f.len = s.len
  f.caret = s.len
  f.anchor = s.len
  f.version = f.version + 1
  std.ui.edit.bind f t coord
}

-- The field worked on let go and taken up again with the selection
-- a..h, as a program writes it between two descriptions.
fn place f ref std.ui.Field, t view byte, a int, h int = {
  std.ui.edit.unbind f
  f.anchor = a
  f.caret = h
  std.ui.edit.bind f t coord
}

-- Whether the text of the field worked on, in t, is s.
fn says t view byte, s str -> bool = {
  if std.ui.edit.ed.len != s.len then return false
  for i in 0..s.len { if t[i] != s[i] then return false }
  true
}

-- Whether the selection of the field worked on is a..h.
fn sel a int, h int -> bool = std.ui.edit.ed.anchor == a && std.ui.edit.ed.head == h

-- What a key with its modifiers came to in the field worked on.
fn key t view byte, code u32, mods u32 -> int = std.ui.edit.key t code mods "" 0

-- Whether a key changed the text or the selection.
fn went t view byte, code u32, mods u32 -> bool = key t code mods == std.ui.edit.CHANGED

-- The keys of s typed into the field worked on from time now, one every
-- gap nanoseconds: the letters, the digits and the space. The time
-- after the last.
fn typed t view byte, s str, now u64, gap u64 -> u64 = {
  var time = now
  for i in 0..s.len {
    assert std.ui.edit.key t (u32 s[i]) 0 s[i..i + 1] time == std.ui.edit.CHANGED
    time = time + gap
  }
  time
}

-- The x of position i on the one row of the line worked on, in 64ths
-- of a unit, as a press says where it is.
fn x64 t view byte, i int -> int = std.ui.edit.to64 (std.ui.edit.xat t 0 i)

-- Left and Right go a grapheme, with Alt a word, with Cmd to the row's
-- ends, as Home and End and Ctrl-A and Ctrl-E do; Up and Down in a line
-- go to its start and end; Shift moves the head and leaves the anchor;
-- Left and Right with a selection and no Shift go to its end on that
-- side. Tab, Escape and a chord the table has not are not the field's;
-- Enter and Cmd-Enter submit a line and Shift-Enter is not its own;
-- the clipboard's chords say COPY and CUT with something selected and
-- PASTE always. None of them changed the text.
fn moves = {
  use std.ui.edit
  begin (ref line) text "one,   two three"
  assert sel 16 16 && edit.ed.rows == 1 && edit.ed.limit == 256 && edit.bound
  assert went text edit.KEY_LEFT 0 && sel 15 15
  assert went text edit.KEY_LEFT SHIFT && sel 15 14
  assert went text edit.KEY_LEFT 0 && sel 14 14
  assert went text edit.KEY_LEFT ALT && sel 11 11
  assert went text edit.KEY_LEFT (ALT | SHIFT) && sel 11 7
  assert went text edit.KEY_RIGHT ALT && sel 11 11
  assert went text edit.KEY_RIGHT (ALT | SHIFT) && sel 11 16
  assert went text edit.KEY_LEFT 0 && sel 11 11
  assert went text edit.KEY_LEFT ALT && sel 7 7 && went text edit.KEY_LEFT ALT && sel 0 0
  assert went text edit.KEY_RIGHT ALT && sel 3 3 && went text edit.KEY_RIGHT ALT && sel 10 10
  assert went text edit.KEY_LEFT META && sel 0 0
  assert went text edit.KEY_RIGHT (META | SHIFT) && sel 0 16
  assert went text edit.KEY_RIGHT 0 && sel 16 16
  assert went text edit.KEY_A CTRL && sel 0 0 && went text edit.KEY_E CTRL && sel 16 16
  assert went text edit.KEY_HOME 0 && sel 0 0 && went text edit.KEY_END 0 && sel 16 16
  assert went text edit.KEY_HOME SHIFT && sel 16 0 && went text edit.KEY_END SHIFT && sel 16 16
  assert went text edit.KEY_B CTRL && sel 15 15 && went text edit.KEY_F CTRL && sel 16 16
  assert went text edit.KEY_UP 0 && sel 0 0 && went text edit.KEY_DOWN 0 && sel 16 16
  assert went text edit.KEY_UP SHIFT && sel 16 0 && went text edit.KEY_DOWN SHIFT && sel 16 16
  assert went text edit.KEY_P CTRL && sel 0 0 && went text edit.KEY_N CTRL && sel 16 16
  assert went text edit.KEY_UP META && sel 0 0 && went text edit.KEY_DOWN (META | SHIFT) && sel 0 16
  assert key text edit.KEY_C META == edit.COPY && key text edit.KEY_X META == edit.CUT && key text edit.KEY_V META == edit.PASTE && sel 0 16
  assert went text edit.KEY_LEFT 0 && sel 0 0
  assert key text edit.KEY_C META == edit.QUIET && key text edit.KEY_X META == edit.QUIET && key text edit.KEY_V META == edit.PASTE
  assert went text edit.KEY_A META && sel 0 16 && went text edit.KEY_RIGHT 0 && sel 16 16
  assert key text edit.KEY_TAB 0 == edit.PASS && key text edit.KEY_TAB SHIFT == edit.PASS && key text edit.KEY_ESC 0 == edit.PASS
  assert key text edit.KEY_ENTER 0 == edit.SUBMIT && key text edit.KEY_KPENTER 0 == edit.SUBMIT && key text edit.KEY_ENTER META == edit.SUBMIT
  assert key text edit.KEY_ENTER SHIFT == edit.PASS && key text edit.KEY_ENTER ALT == edit.PASS && key text edit.KEY_ENTER (META | SHIFT) == edit.PASS
  assert key text edit.KEY_X CTRL == edit.PASS && key text edit.KEY_F META == edit.PASS && key text edit.KEY_X ALT == edit.PASS
  assert key text edit.KEY_LEFT CTRL == edit.PASS && key text edit.KEY_LEFT (META | ALT) == edit.PASS && key text edit.KEY_UP ALT == edit.PASS
  assert key text edit.KEY_A (META | SHIFT) == edit.PASS && key text edit.KEY_BACKSPACE (ALT | SHIFT) == edit.PASS && key text edit.KEY_DELETE META == edit.PASS
  assert says text "one,   two three" && sel 16 16
  edit.unbind (ref line)
  assert !edit.bound && line.len == 16 && line.caret == 16 && line.anchor == 16 && line.id != 0
  print "ui_edit: a line's keys moved its caret by graphemes, by words and to its ends, Shift moved the head alone, a move with a selection went to its end on that side, and each key came to what the table says\n"
}

-- Backspace and Delete take a grapheme, with Alt to the word's edge,
-- Cmd-Backspace to the row's start and Ctrl-K to its end; Ctrl-H and
-- Ctrl-D are Backspace and Delete. Any of them with a selection takes
-- the selection. At the text's edge there is nothing to take and the
-- key is QUIET. A typed character takes the selection's place. The
-- bytes a shorter text leaves after its end are erased.
fn deletes = {
  use std.ui.edit
  begin (ref line) text "one,   two three"
  assert went text edit.KEY_BACKSPACE ALT && says text "one,   two " && sel 11 11 && text[11] == 0 && text[15] == 0
  assert went text edit.KEY_BACKSPACE ALT && says text "one,   " && sel 7 7
  assert went text edit.KEY_HOME 0 && key text edit.KEY_BACKSPACE 0 == edit.QUIET && key text edit.KEY_BACKSPACE ALT == edit.QUIET && key text edit.KEY_BACKSPACE META == edit.QUIET
  assert went text edit.KEY_DELETE ALT && says text ",   " && sel 0 0
  assert went text edit.KEY_DELETE 0 && says text "   " && went text edit.KEY_D CTRL && says text "  "
  assert went text edit.KEY_END 0 && key text edit.KEY_DELETE 0 == edit.QUIET && key text edit.KEY_DELETE ALT == edit.QUIET && key text edit.KEY_K CTRL == edit.QUIET
  assert went text edit.KEY_H CTRL && says text " " && went text edit.KEY_BACKSPACE SHIFT && says text "" && text[0] == 0
  assert key text edit.KEY_BACKSPACE 0 == edit.QUIET && key text edit.KEY_DELETE 0 == edit.QUIET && !went text edit.KEY_A META == false
  edit.unbind (ref line)
  begin (ref line) text "abc def ghi"
  place (ref line) text 6 6
  assert went text edit.KEY_BACKSPACE META && says text "f ghi" && sel 0 0
  assert went text edit.KEY_RIGHT 0 && went text edit.KEY_K CTRL && says text "f" && sel 1 1
  edit.unbind (ref line)
  begin (ref line) text "abc def"
  assert went text edit.KEY_LEFT (ALT | SHIFT) && sel 7 4 && went text edit.KEY_BACKSPACE 0 && says text "abc " && sel 4 4
  assert went text edit.KEY_LEFT (META | SHIFT) && sel 4 0 && went text edit.KEY_DELETE 0 && says text "" && sel 0 0
  let _ = typed text "abc" 0 0
  assert went text edit.KEY_LEFT SHIFT && went text edit.KEY_LEFT SHIFT && sel 3 1
  let _ = typed text "x" 0 0
  assert says text "ax" && sel 2 2 && text[2] == 0
  assert went text edit.KEY_A META && went text edit.KEY_BACKSPACE ALT && says text ""
  edit.unbind (ref line)
  begin (ref line) text "abc def ghi"
  place (ref line) text 4 7
  assert went text edit.KEY_BACKSPACE META && says text "abc  ghi" && sel 4 4
  edit.unbind (ref line)
  begin (ref line) text "abc def ghi"
  place (ref line) text 4 7
  assert went text edit.KEY_K CTRL && says text "abc  ghi" && sel 4 4
  edit.unbind (ref line)
  print "ui_edit: Backspace and Delete took the selection, whatever was held with them, else a grapheme, a word or the row to its edge, a typed character took the selection's place, and what a shorter text left was erased\n"
}

-- Text past ASCII. A position is a grapheme's edge: a base and its
-- combining mark, an emoji and its skin tone, three people joined by
-- zero width joiners and a flag's two regional indicators are each one
-- step of the caret and one deletion, and of three flags and a half the
-- caret stops after each pair. A place a program names inside one goes
-- to its end at bind, and the record says so at unbind. A mark typed
-- before joins what is typed: the caret is after both. Inter draws "->"
-- as one arrow of two characters: the place between them stays, with
-- an x of its own, and a hit there finds it.
fn graphemes = {
  use std.ui.edit
  begin (ref line) text "x⃗y"
  assert edit.ed.len == 5 && went text edit.KEY_LEFT 0 && sel 4 4 && went text edit.KEY_LEFT 0 && sel 0 0 && went text edit.KEY_RIGHT 0 && sel 4 4
  assert went text edit.KEY_BACKSPACE 0 && says text "y" && sel 0 0
  edit.unbind (ref line)
  begin (ref line) text "👍🏽"
  assert edit.ed.len == 8 && went text edit.KEY_LEFT 0 && sel 0 0 && went text edit.KEY_RIGHT SHIFT && sel 0 8
  assert went text edit.KEY_LEFT 0 && went text edit.KEY_DELETE 0 && says text "" && text[0] == 0 && text[7] == 0
  edit.unbind (ref line)
  begin (ref line) text "a👨‍👩‍👧b"
  assert edit.ed.len == 20 && went text edit.KEY_LEFT 0 && sel 19 19 && went text edit.KEY_LEFT 0 && sel 1 1 && went text edit.KEY_RIGHT 0 && sel 19 19
  place (ref line) text 5 12
  assert sel 19 19
  place (ref line) text 1 8
  assert sel 1 19 && went text edit.KEY_BACKSPACE 0 && says text "ab"
  edit.unbind (ref line)
  begin (ref line) text "🇸🇪🇺🇸🇯🇵🇫"
  assert edit.ed.len == 28 && went text edit.KEY_LEFT 0 && sel 24 24 && went text edit.KEY_LEFT 0 && sel 16 16 && went text edit.KEY_LEFT 0 && sel 8 8
  place (ref line) text 12 12
  assert sel 16 16
  place (ref line) text 4 20
  assert sel 8 24
  edit.unbind (ref line)
  assert line.anchor == 8 && line.caret == 24
  edit.bind (ref line) text coord
  place (ref line) text 16 16
  assert went text edit.KEY_BACKSPACE 0 && edit.ed.len == 20 && sel 8 8 && went text edit.KEY_DELETE 0 && edit.ed.len == 12 && text[8] == 0xF0 && text[11] == 0xAB
  edit.unbind (ref line)
  var mark = arr 2 byte
  mark[0] = 0xCC
  mark[1] = 0x81
  begin (ref line) text mark
  assert sel 2 2 && went text edit.KEY_HOME 0 && sel 0 0
  let _ = typed text "e" 0 0
  assert edit.ed.len == 3 && text[0] == 101 && sel 3 3
  edit.unbind (ref line)
  begin (ref line) text "a->b"
  var run = edit.shaped text[0..4]
  assert run.glyphs.len == 3 && run.glyphs[1].cluster == 1 && run.glyphs[2].cluster == 3
  let x1 = edit.xat text 0 1
  let x2 = edit.xat text 0 2
  let x3 = edit.xat text 0 3
  assert edit.xat text 0 0 == 0 && x1 > 0 && x2 > x1 && x3 > x2 && edit.xat text 0 4 == run.advance
  assert went text edit.KEY_LEFT 0 && sel 3 3 && went text edit.KEY_LEFT 0 && sel 2 2 && went text edit.KEY_LEFT 0 && sel 1 1
  let p, under = edit.hit text 0 (x2 + 1)
  let q, before = edit.hit text 0 (x2 - 1)
  let end, none = edit.hit text 0 run.advance
  assert p == 2 && under == 2 && q == 2 && before == 1 && end == 4 && none == -1
  assert went text edit.KEY_RIGHT 0 && sel 2 2 && went text edit.KEY_BACKSPACE 0 && says text "a>b" && sel 1 1
  edit.unbind (ref line)
  for place in 1..7 {
    begin (ref line) text "€👍"
    edit.unbind (ref line)
    line.caret = place
    line.anchor = place
    edit.bind (ref line) text coord
    let edge = if place <= 3 then 3 else 7
    if !sel edge edge then {
      print "ui_edit: a caret written at " place " of a text of three bytes and four was bound at " edit.ed.head "\n"
      panic "ui_edit: FAILED: a place inside a character's bytes was not brought to the grapheme's end\n"
    }
    edit.unbind (ref line)
  }
  begin (ref line) text "€👍"
  edit.unbind (ref line)
  line.caret = 2
  line.anchor = 2
  edit.bind (ref line) text coord
  assert went text edit.KEY_BACKSPACE 0 && edit.ed.len == 4 && text[0] == 0xF0 && sel 0 0
  edit.unbind (ref line)
  print "ui_edit: a base and its mark, an emoji with its modifier, a family of three and a flag were each one step of the caret and one deletion, a place inside one or inside a character's bytes went to its end, and Inter's arrow kept the place between its two characters\n"
}

-- A word is letters, digits and the low line, with an apostrophe or a
-- full stop that has one on both sides, and a letter past ASCII is one;
-- a full-width form counts as its ASCII character, and other full-width
-- and half-width punctuation and signs are none;
-- an emoji is none. The next word's end and the last word's start pass
-- over what is between. The word at a place is its start and end, and
-- at a place in no word the one grapheme there.
fn words = {
  use std.ui.edit std.text
  begin (ref line) text "don't e.g. naïve 👍ok_1"
  assert edit.ed.len == 26
  assert edit.wordend text 0 == 5 && edit.wordend text 5 == 9 && edit.wordend text 9 == 17 && edit.wordend text 17 == 26 && edit.wordend text 26 == 26
  assert edit.wordstart text 26 == 22 && edit.wordstart text 22 == 11 && edit.wordstart text 11 == 6 && edit.wordstart text 6 == 0 && edit.wordstart text 0 == 0
  let a, b = edit.wordat text 13
  let c, d = edit.wordat text 5
  let e, g = edit.wordat text 18
  let h, i = edit.wordat text 9
  let j, k = edit.wordat text 3
  assert a == 11 && b == 17 && c == 5 && d == 6 && e == 18 && g == 22 && h == 9 && i == 10 && j == 0 && k == 5
  assert text.wordy 95 && text.wordy 0xE9 && !text.wordy 0xD7 && !text.wordy 0x2014 && !text.wordy 0x3001 && !text.wordy 0x1F44D && !text.wordy 32
  edit.unbind (ref line)
  begin (ref line) text "a..b 'c' x."
  assert edit.wordend text 0 == 1 && edit.wordend text 1 == 4 && edit.wordend text 4 == 7 && edit.wordend text 7 == 10 && edit.wordstart text 11 == 9 && edit.wordstart text 9 == 6
  edit.unbind (ref line)
  begin (ref line) text "你好，世界！Ｇ＿１（ｘ）"
  assert edit.ed.len == 36
  assert edit.wordend text 0 == 6 && edit.wordend text 6 == 15 && edit.wordend text 15 == 27 && edit.wordend text 27 == 33 && edit.wordend text 33 == 36
  assert edit.wordstart text 36 == 30 && edit.wordstart text 30 == 18 && edit.wordstart text 18 == 9 && edit.wordstart text 9 == 0
  let l, m = edit.wordat text 3
  let n, o = edit.wordat text 6
  let p, q = edit.wordat text 21
  assert l == 0 && m == 6 && n == 6 && o == 9 && p == 18 && q == 27
  assert text.wordy 0xFF10 && text.wordy 0xFF19 && text.wordy 0xFF21 && text.wordy 0xFF3A && text.wordy 0xFF3F && text.wordy 0xFF41 && text.wordy 0xFF5A && text.wordy 0xFF66 && text.wordy 0xFFDC
  assert !text.wordy 0xFF01 && !text.wordy 0xFF0F && !text.wordy 0xFF1A && !text.wordy 0xFF20 && !text.wordy 0xFF3B && !text.wordy 0xFF40 && !text.wordy 0xFF5B && !text.wordy 0xFF65 && !text.wordy 0xFFE0 && !text.wordy 0xFFEE
  edit.unbind (ref line)
  begin (ref line) text "１．５ ｄｏｎ＇ｔ"
  assert edit.ed.len == 25
  assert edit.wordend text 0 == 9 && edit.wordend text 9 == 25 && edit.wordstart text 25 == 10 && edit.wordstart text 10 == 0
  let r, s = edit.wordat text 3
  let u, v = edit.wordat text 19
  assert r == 0 && s == 9 && u == 10 && v == 25
  edit.unbind (ref line)
  begin (ref line) text "ａ．．ｂ ＇ｃ＇ ｘ．"
  assert edit.ed.len == 29
  assert edit.wordend text 0 == 3 && edit.wordend text 3 == 12 && edit.wordend text 12 == 19 && edit.wordend text 19 == 26 && edit.wordstart text 29 == 23 && edit.wordstart text 23 == 16
  let w, x = edit.wordat text 3
  let y, z = edit.wordat text 13
  assert w == 3 && x == 6 && y == 13 && z == 16
  edit.unbind (ref line)
  print "ui_edit: words were letters and digits with an apostrophe or a full stop between them, past ASCII too, an emoji was none, and a place in no word was its one grapheme\n"
}

-- A field's text is at most its array: a paste goes in as far as it
-- fits, to a code point, and one of which nothing fits changes
-- nothing, as a character typed there does; a deletion goes all the
-- same, and what takes a selection's place has that room too. A length
-- a program says past its array is the array's. A line drops a paste's
-- line feeds and carriage returns and takes none typed into it by an
-- edit. A text is UTF-8 with no control but the tab, and in a field of
-- many lines the line feed, and without U+2028 and U+2029; a paste of
-- anything else is false, and so is one longer than any field holds.
-- What a paste gathered is erased.
fn limits = {
  use std.ui.edit std.ui
  begin (ref short) tight "one xy"
  assert edit.ed.limit == 8
  assert edit.paste tight "abc" 0 && says tight "one xyab" && sel 8 8
  assert edit.paste tight "c" 0 && says tight "one xyab" && sel 8 8
  assert edit.key tight edit.KEY_X 0 "x" 0 == edit.QUIET && says tight "one xyab"
  assert went tight edit.KEY_BACKSPACE 0 && says tight "one xya"
  assert edit.paste tight "é" 0 && says tight "one xya" && sel 7 7
  assert edit.paste tight "zé" 0 && says tight "one xyaz" && sel 8 8
  assert went tight edit.KEY_LEFT SHIFT && went tight edit.KEY_LEFT SHIFT && sel 8 6
  assert edit.paste tight "ééé" 0 && says tight "one xyé" && sel 8 8 && edit.ed.len == 8
  assert went tight edit.KEY_LEFT SHIFT && sel 8 6
  let _ = typed tight "q" 0 0
  assert says tight "one xyq" && sel 7 7 && tight[7] == 0
  for i in edit.top..edit.undone.len { assert edit.undone[i] == 0 }
  edit.unbind (ref short)
  short.len = 100
  short.caret = 90
  short.anchor = -3
  edit.bind (ref short) tight coord
  assert edit.ed.len == 8 && sel 0 8
  edit.unbind (ref short)
  assert short.len == 8 && short.caret == 8 && short.anchor == 0
  begin (ref line) text "one "
  assert !edit.edit text 0 0 "a\nb" false 0 && edit.paste text "x\r\ny\n" 0 && says text "one xy" && sel 6 6
  assert !edit.paste text "0\0" 0 && edit.paste text "\t" 0 && says text "one xy\t"
  var c1 = arr 2 byte
  c1[0] = 0xC2
  c1[1] = 0x80
  assert !edit.holds c1 && !edit.paste text c1 0
  c1[1] = 0x9B
  assert !edit.holds c1
  c1[1] = 0xA0
  assert edit.holds c1
  c1[0] = 0xFF
  assert !edit.holds c1 && !edit.holds c1[1..2] && !edit.paste text c1 0
  var sep = arr 3 byte
  sep[0] = 0xE2
  sep[1] = 0x80
  sep[2] = 0xA8
  assert !edit.holds sep && !edit.paste text sep 0
  sep[2] = 0xA9
  assert !edit.holds sep && !edit.holds sep[0..2]
  var del = arr 1 byte
  del[0] = 127
  assert !edit.holds del && !edit.paste text del 0
  var feed = arr 1 byte
  feed[0] = 10
  assert !edit.holds feed
  for i in 0..huge.len { huge[i] = if i % 100 == 9 then 13 else 97 }
  assert edit.paste text huge 0 && edit.ed.len == 256 && sel 256 256
  for i in edit.top..edit.undone.len { assert edit.undone[i] == 0 }
  assert says text[0..7] "one xy\t" == false && text[6] == 9 && text[7] == 97 && text[255] == 97
  assert went text edit.KEY_A META && went text edit.KEY_BACKSPACE 0 && text[0] == 0 && text[255] == 0
  edit.unbind (ref line)
  let was = line.len
  assert !ui.set (ref line) huge huge && line.len == was && ui.set (ref line) huge huge[0..65536] && ui.set (ref line) huge ""
  begin (ref note) page ""
  assert edit.holds feed && edit.paste page "a\r\nb" 0 && says page "a\nb" && !edit.holds sep
  assert went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0
  edit.unbind (ref note)
  print "ui_edit: a text as long as its array took no more, typed or pasted, but what fit to a code point; a paste lost its line ends in a line; and controls, separators and what is no UTF-8 were no text\n"
}

-- No step is kept, whichever field's, and the steps' bytes are erased.
fn clear = {
  use std.ui.edit
  while edit.steps > 0 { edit.forget edit.undo[0].key 0 false }
  assert edit.top == 0
  for b in edit.undone { assert b == 0 }
}

-- The undo steps of one field. What is typed is one step a word and
-- the spaces after it, and a new step after a pause of GROUP; a move
-- ends the step being typed. A deletion and a paste are each a step,
-- and what is typed over a selection is one that puts the selection
-- back. Redo does again what was undone, until an edit. A paste the
-- field does not take leaves what can be done again, and nothing
-- pasted is no step. A key whose time is before the last typed one's
-- starts a step. A selection the program wrote leaves the steps.
fn undoes = {
  use std.ui.edit
  clear ()
  begin (ref line) text ""
  var t = typed text "one two" (1000 * MS) (10 * MS)
  t = typed text "three" (t + 450 * MS) (10 * MS)
  assert says text "one twothree" && edit.steps == 3 && edit.undo[2].key == line.id && edit.undo[2].typed && edit.top == 12
  assert went text edit.KEY_Z META && says text "one two" && sel 7 7
  assert went text edit.KEY_Z META && says text "one " && sel 4 4
  assert went text edit.KEY_Z META && says text "" && key text edit.KEY_Z META == edit.QUIET
  assert went text edit.KEY_Z (META | SHIFT) && says text "one " && sel 4 4
  assert went text edit.KEY_Z (META | SHIFT) && went text edit.KEY_Z (META | SHIFT) && says text "one twothree" && sel 12 12
  assert key text edit.KEY_Z (META | SHIFT) == edit.QUIET
  assert went text edit.KEY_BACKSPACE ALT && says text "one " && went text edit.KEY_Z META && says text "one twothree" && sel 12 12
  assert went text edit.KEY_A META
  let _ = typed text "x" 0 0
  assert says text "x" && went text edit.KEY_Z META && says text "one twothree" && sel 0 12
  let _ = typed text "yab" 0 0
  assert says text "yab" && key text edit.KEY_Z (META | SHIFT) == edit.QUIET && edit.steps == 4
  assert went text edit.KEY_LEFT 0 && went text edit.KEY_RIGHT 0
  let _ = typed text "c" 0 0
  assert says text "yabc" && went text edit.KEY_Z META && says text "yab" && went text edit.KEY_Z META && says text "one twothree" && sel 0 12
  assert went text edit.KEY_Z (META | SHIFT) && went text edit.KEY_Z (META | SHIFT) && says text "yabc" && sel 4 4
  assert went text edit.KEY_Z META && says text "yab" && !edit.paste text "0\0" 0 && went text edit.KEY_Z (META | SHIFT) && says text "yabc"
  let before = edit.steps
  assert edit.paste text "" 0 && edit.paste text "\r" 0 && edit.steps == before
  assert edit.paste text "pq" 0 && edit.steps == before + 1 && went text edit.KEY_Z META && says text "yabc"
  assert went text edit.KEY_A META && went text edit.KEY_BACKSPACE 0
  assert edit.key text edit.KEY_X 0 "x" (1000 * MS) == edit.CHANGED && edit.key text edit.KEY_X 0 "x" (500 * MS) == edit.CHANGED && edit.key text edit.KEY_X 0 "x" (510 * MS) == edit.CHANGED && says text "xxx"
  assert went text edit.KEY_Z META && says text "x" && went text edit.KEY_Z (META | SHIFT) && says text "xxx"
  let kept = edit.steps
  place (ref line) text 1 2
  assert edit.steps == kept && sel 1 2 && went text edit.KEY_Z META && says text "x"
  edit.unbind (ref line)
  print "ui_edit: typing was a step a word and its spaces and a step after a pause, a deletion, a paste and what was typed over a selection each one, redo did again what was undone until an edit, a refused paste kept what could be done again, and a key from before the last one was a step\n"
}

-- The steps are one list for all the window's fields. An undo in a
-- field takes out that field's last step and a redo does it again,
-- whatever was typed into another since; what is typed into one field,
-- then another, then the first again is a step each. STEPS steps are
-- kept between them, and one more takes the place of the oldest,
-- whichever field's.
fn shared = {
  use std.ui.edit
  clear ()
  begin (ref line) text ""
  let _ = typed text "a" 0 0
  edit.unbind (ref line)
  begin (ref other) more ""
  let _ = typed more "b" 0 0
  edit.unbind (ref other)
  edit.bind (ref line) text coord
  let _ = typed text "c" 0 0
  assert says text "ac" && edit.steps == 3 && edit.undo[0].key == line.id && edit.undo[1].key == other.id && edit.undo[2].key == line.id
  edit.unbind (ref line)
  edit.bind (ref other) more coord
  let _ = typed more "d" 0 0
  assert says more "bd" && edit.steps == 4
  edit.unbind (ref other)
  edit.bind (ref line) text coord
  assert went text edit.KEY_Z META && says text "a" && sel 1 1
  assert went text edit.KEY_Z META && says text "" && key text edit.KEY_Z META == edit.QUIET
  assert went text edit.KEY_Z (META | SHIFT) && says text "a" && sel 1 1 && edit.steps == 4
  edit.unbind (ref line)
  edit.bind (ref other) more coord
  assert says more "bd" && went more edit.KEY_Z META && says more "b" && went more edit.KEY_Z (META | SHIFT) && says more "bd"
  assert key more edit.KEY_Z (META | SHIFT) == edit.QUIET
  edit.unbind (ref other)
  edit.bind (ref line) text coord
  assert went text edit.KEY_Z (META | SHIFT) && says text "ac" && key text edit.KEY_Z (META | SHIFT) == edit.QUIET
  edit.unbind (ref line)
  clear ()
  begin (ref line) text ""
  assert edit.paste text "a" 0
  edit.unbind (ref line)
  begin (ref other) more ""
  for _ in 0..63 { assert edit.paste more "b" 0 }
  assert edit.steps == edit.STEPS && edit.undo[0].key == line.id && edit.top == 64
  assert edit.paste more "b" 0 && edit.steps == edit.STEPS && edit.undo[0].key == other.id && edit.ed.len == 64 && edit.top == 64
  for _ in 0..edit.STEPS { assert went more edit.KEY_Z META }
  assert key more edit.KEY_Z META == edit.QUIET && edit.ed.len == 0
  edit.unbind (ref other)
  edit.bind (ref line) text coord
  assert key text edit.KEY_Z META == edit.QUIET && says text "a"
  edit.unbind (ref line)
  print "ui_edit: an undo in one field took out its own last step and a redo did it again after another field was typed in, typing in one, the other and the first was a step each, and a 65th step took the place of the other field's oldest\n"
}

-- The program's own writes. A text it set (std.ui.set), or wrote and
-- gave another version, has no step that undoes, and the rows of a
-- field of many lines are laid out for it, though it is as long as
-- the one before; the steps of the text as it was go at the field's
-- next edit. A set of more than the array holds is false and nothing
-- changed. A text written with no other version is not known to be
-- another: an undo and a redo there end no program, and leave the
-- selection within the text.
fn written = {
  use std.ui.edit std.ui
  clear ()
  roomy (ref note) page 60
  edit.bind (ref note) page coord
  assert edit.paste page "aaaa bbbb cccc dddd" 0 && edit.ed.rows == 4 && edit.steps == 1
  edit.unbind (ref note)
  let was = note.version
  ui.changed = false
  assert ui.set (ref note) page "a\nb\nc\nd\ne\nf\ng\nh\ni\nj" && note.len == 19 && note.caret == 19 && note.anchor == 19 && note.version != was && ui.changed
  edit.bind (ref note) page coord
  assert edit.ed.rows == 10 && key page edit.KEY_Z META == edit.QUIET && says page "a\nb\nc\nd\ne\nf\ng\nh\ni\nj" && edit.steps == 1
  edit.unbind (ref note)
  let words = "aaaa\n\n\n\n\n\nbbbb cccc"
  for i in 0..words.len { page[i] = words[i] }
  note.version = note.version + 1
  edit.bind (ref note) page coord
  assert words.len == 19 && edit.ed.rows == 8 && key page edit.KEY_Z META == edit.QUIET && key page edit.KEY_Z (META | SHIFT) == edit.QUIET && says page words && edit.steps == 1
  let _ = typed page "x" 0 0
  assert edit.steps == 1 && edit.undo[0].version == note.version && edit.undo[0].put == 1 && went page edit.KEY_Z META && says page words
  assert went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0
  edit.unbind (ref note)
  let tightwas = short.version
  assert !ui.set (ref short) tight "123456789" && short.version == tightwas && ui.set (ref short) tight "12345678" && short.len == 8 && ui.set (ref short) tight "" && tight[0] == 0 && tight[7] == 0
  clear ()
  begin (ref line) text ""
  let _ = typed text "abcdef" 0 0
  edit.unbind (ref line)
  line.len = 2
  edit.bind (ref line) text coord
  assert key text edit.KEY_Z META == edit.QUIET && edit.ed.len == 2 && edit.steps == 0
  let _ = typed text "cd" 0 0
  edit.unbind (ref line)
  text[2] = 120
  text[3] = 121
  edit.bind (ref line) text coord
  let _ = key text edit.KEY_Z META
  let _ = key text edit.KEY_Z (META | SHIFT)
  assert edit.ed.len <= 256 && edit.ed.head <= edit.ed.len && edit.ed.anchor <= edit.ed.len
  edit.unbind (ref line)
  var mark = arr 2 byte
  mark[0] = 0xCC
  mark[1] = 0x81
  begin (ref line) text mark
  assert went text edit.KEY_HOME 0
  let _ = typed text "e" 0 0
  assert sel 3 3 && went text edit.KEY_Z META && sel 0 0 && edit.ed.len == 2
  edit.unbind (ref line)
  line.len = 0
  edit.bind (ref line) text coord
  let _ = key text edit.KEY_Z (META | SHIFT)
  assert edit.ed.head <= edit.ed.len && edit.ed.anchor <= edit.ed.len
  let _ = key text edit.KEY_BACKSPACE 0
  let _ = key text edit.KEY_DELETE 0
  edit.unbind (ref line)
  begin (ref line) text "ab\ncd"
  let made = edit.edits
  assert edit.ed.rows == 1 && went text edit.KEY_BACKSPACE 0 && says text "ab\nc" && edit.edits == made + 1
  let r0, r1 = row 0
  assert edit.ed.rows == 1 && r0 == 0 && r1 == 4
  let _ = typed text "e" 0 0
  let a, b = row 0
  assert says text "ab\nce" && a == 0 && b == 5 && edit.edits == made + 2
  assert went text edit.KEY_LEFT 0 && edit.edits == made + 2 && went text edit.KEY_Z META && says text "ab\nc" && edit.edits == made + 3
  edit.unbind (ref line)
  print "ui_edit: a text the program set, or wrote and gave another version, had no step that undoes and its rows laid out anew, its old steps going at the next edit; a set past the array was refused; a line with a line feed its program wrote stayed one row through an edit, and each edit and undo was counted, a move not; and an undo after a write that said nothing ended no program\n"
}

-- A secret is one word, so that no move says where its words are; its
-- positions are its dots', DOT apart, whatever its graphemes are; its
-- selection is not copied or cut; and what is typed or pasted into it
-- is no step, while the steps another field has stay that field's.
fn secrets = {
  use std.ui.edit
  clear ()
  begin (ref line) text ""
  let _ = typed text "kept" 0 0
  assert edit.steps == 1
  edit.unbind (ref line)
  begin (ref secret) dots "abc dé"
  assert edit.ed.len == 7 && edit.wordend dots 0 == 7 && edit.wordstart dots 7 == 0
  let a, b = edit.wordat dots 2
  assert a == 0 && b == 7 && went dots edit.KEY_LEFT ALT && sel 0 0 && went dots edit.KEY_RIGHT ALT && sel 7 7
  assert edit.xat dots 0 0 == 0 && edit.xat dots 0 3 == edit.tofont (3 * edit.DOT) && edit.xat dots 0 7 == edit.tofont (6 * edit.DOT)
  let p, under = edit.hit dots 0 (edit.tofont (2 * edit.DOT + 40))
  let q, before = edit.hit dots 0 (edit.tofont (2 * edit.DOT - 40))
  let end, none = edit.hit dots 0 (edit.tofont (9 * edit.DOT))
  assert p == 2 && under == 2 && q == 2 && before == 1 && end == 7 && none == -1
  edit.press dots (5 * edit.DOT + 20) 4 1
  assert sel 5 5
  edit.press dots (5 * edit.DOT + 20) 4 2
  assert sel 0 7
  edit.release ()
  edit.unbind (ref secret)
  begin (ref secret) dots "!bc dé"
  edit.press dots (9 * edit.DOT) 4 2
  assert sel 0 7
  edit.drag dots (9 * edit.DOT) 4
  assert sel 0 7
  edit.release ()
  edit.unbind (ref secret)
  begin (ref secret) dots "abc dé"
  assert went dots edit.KEY_A META && sel 0 7
  assert key dots edit.KEY_C META == edit.QUIET && key dots edit.KEY_X META == edit.QUIET && key dots edit.KEY_V META == edit.PASTE && says dots "abc dé"
  let _ = typed dots "xy" 0 0
  assert says dots "xy" && edit.steps == 1 && edit.undo[0].key == line.id && key dots edit.KEY_Z META == edit.QUIET && says dots "xy"
  assert edit.paste dots "pw" 0 && says dots "xypw" && edit.steps == 1 && key dots edit.KEY_Z META == edit.QUIET
  assert went dots edit.KEY_BACKSPACE ALT && says dots "" && key dots edit.KEY_Z META == edit.QUIET && dots[0] == 0 && dots[3] == 0 && edit.steps == 1 && edit.top == 4
  edit.unbind (ref secret)
  edit.bind (ref line) text coord
  assert went text edit.KEY_Z META && says text "" && went text edit.KEY_Z (META | SHIFT) && says text "kept"
  edit.unbind (ref line)
  print "ui_edit: a secret was one word, at a second press past its dots too whatever it begins with, placed by its dots, not copied or cut, and kept no step, and another field's steps stayed that field's\n"
}

-- The pointer. A press puts the caret at the edge nearest it, on the
-- line's one row whatever its y, inside the box's padding; a drag
-- selects from there to the edge nearest the pointer, so a hand that
-- moves by a quarter of a glyph selects nothing. A second press takes
-- the word under it, the one grapheme where there is no word, and past
-- the text the row's last word, and its drag goes by words either way;
-- a third takes all, and its drag leaves all. With Shift a press moves
-- the head and its drag keeps the anchor. A drag ends where the text
-- becomes another, and is of the field its press was on.
fn presses = {
  use std.ui.edit
  begin (ref line) text "abcdef"
  let x1 = x64 text 1
  let x2 = x64 text 2
  let x3 = x64 text 3
  edit.press text (x2 + 1) 6 1
  assert sel 2 2 && edit.dragging == 1 && edit.dragof == line.id
  edit.drag text (x2 + (x3 - x2) / 4) 6
  assert sel 2 2
  edit.drag text (x3 - (x3 - x2) / 4) 6
  assert sel 2 3
  edit.drag text (x1 + 1) 6
  assert sel 2 1
  edit.drag text (0 - 640) 6
  assert sel 2 0
  edit.drag text (x64 text 6 + 640) 300
  assert sel 2 6
  edit.release ()
  assert edit.dragging == 0
  edit.drag text x1 6
  assert sel 2 6
  edit.press text x2 220 1
  assert sel 2 2
  edit.release ()
  edit.press text x2 6 3
  assert sel 0 6 && edit.dragging == 3
  edit.drag text x1 6
  assert sel 0 6
  edit.release ()
  edit.press text x2 6 4
  assert sel 0 6
  edit.release ()
  edit.ed.padx = 8
  edit.ed.pady = 4
  edit.press text (8 * 64 + x3 + 1) 10 1
  assert sel 3 3
  edit.release ()
  edit.ed.padx = 0
  edit.ed.pady = 0
  edit.press text (x64 text 6 + 64) 6 1
  assert sel 6 6 && edit.dragging == 1
  edit.unbind (ref line)
  begin (ref short) tight "zz"
  edit.drag tight 0 6
  assert sel 2 2 && edit.dragging == 1 && edit.dragof == line.id
  edit.unbind (ref short)
  edit.bind (ref line) text coord
  assert edit.paste text "x" 0 && edit.dragging == 0 && says text "abcdefx" && sel 7 7
  edit.drag text 0 6
  assert sel 7 7
  edit.release ()
  edit.press text (x64 text 6 + 64) 6 1
  assert sel 6 6 && edit.dragging == 1
  edit.unbind (ref line)
  begin (ref line) text "€€€"
  edit.drag text 0 6
  assert sel 9 9 && edit.dragging == 0
  edit.unbind (ref line)
  begin (ref line) text "abcdefx"
  edit.unbind (ref line)
  begin (ref line) text "one two  x"
  edit.press text (x64 text 1) 6 2
  edit.drag text (-640) 6
  assert sel 0 3
  edit.release ()
  let w = x64 text 5
  edit.press text (w + 1) 6 2
  assert sel 4 7 && edit.dragging == 2
  edit.drag text (x64 text 1) 6
  assert sel 7 0
  edit.drag text (x64 text 9 + 1) 6
  assert sel 4 10
  edit.drag text (x64 text 7 + 1) 6
  assert sel 4 8
  edit.drag text (w + 1) 6
  assert sel 4 7
  edit.release ()
  edit.press text (x64 text 7 + 1) 6 2
  assert sel 7 8
  edit.release ()
  edit.press text (x64 text 10 + 640) 6 2
  assert sel 9 10
  edit.release ()
  edit.unbind (ref line)
  begin (ref line) text "one two "
  edit.press text (x64 text 8 + 640) 6 2
  assert sel 4 7
  edit.release ()
  edit.unbind (ref line)
  print "ui_edit: a press put the caret at the nearest edge, its second took a word and its third all, a drag selected from the press by each, and a drag ended at a text its program wrote and where the text became another and was no other field's\n"
}

-- A line longer than its room is scrolled the least that keeps its
-- head in view, a 64th of a unit past it for the caret: to the end as
-- it is typed, back to the start at Home, and not at all while the
-- head moves inside what shows. The record keeps the scroll.
fn scrolls = {
  use std.ui.edit
  let room = 40 * 64
  begin (ref line) text ""
  edit.ed.room = room
  let _ = typed text "abcdefghijklmnopqrstuvwxyz" 0 0
  let wide = x64 text 26
  assert wide > room && edit.ed.scrollx == wide + 64 - room && edit.ed.moved
  assert went text edit.KEY_LEFT 0 && edit.ed.scrollx == wide + 64 - room
  assert went text edit.KEY_HOME 0 && edit.ed.scrollx == 0 && went text edit.KEY_RIGHT 0 && edit.ed.scrollx == 0
  assert went text edit.KEY_END 0 && edit.ed.scrollx == wide + 64 - room
  edit.press text 64 6 1
  let first = edit.ed.head
  assert first > 15 && first < 26 && x64 text first >= edit.ed.scrollx && edit.ed.scrollx == wide + 64 - room
  edit.release ()
  edit.unbind (ref line)
  assert line.scrollx == wide + 64 - room
  edit.bind (ref line) text coord
  edit.ed.room = room
  assert edit.ed.scrollx == wide + 64 - room && !edit.ed.moved
  assert went text edit.KEY_A META && went text edit.KEY_BACKSPACE 0 && edit.ed.scrollx == 0
  edit.unbind (ref line)
  print "ui_edit: a line longer than its room scrolled to keep its head in view and no further\n"
}

-- The room, in units, that the layout gave field f's rows: what its
-- next bind lays them out for (std.ui.describe).
fn roomy f ref std.ui.Field, t view byte, room int = {
  use std.ui.edit
  edit.bind f t coord
  edit.unbind f
  let _ = edit.roomed f.id room 0
}

-- Row r of the field of many lines worked on.
fn row r int -> int, int = {
  let it = std.ui.edit.rowat r
  int it.start, int it.end
}

-- A field of many lines. Its rows partition its text but for the spaces
-- or the line feed a row ended at, and an empty paragraph is a row. Up
-- and Down keep the x the moves began at, from the first row go to the
-- text's start and from the last to its end. Enter breaks the line and
-- Cmd-Enter submits; in a field that says ENTER, Enter submits and
-- Shift-Enter breaks the line. Cmd-Left and Cmd-Right are the row's
-- ends, and at the end of a row that was cut inside a word the caret
-- stays on that row (upstream), which the record keeps. A press is on
-- the row its y says, the last row's end below them, and the rows
-- scrolled up count. A row's part of the selection is what it has of
-- it, and whether the selection goes on past its line feed.
fn lines = {
  use std.ui.edit std.ui
  roomy (ref note) page 60
  edit.bind (ref note) page coord
  assert edit.ed.room == 60 * 64 && edit.ed.rows == 1
  assert edit.paste page "aaaa bbbb cccc dddd\n\nxy" 0 && edit.ed.rows == 6 && sel 23 23
  for r in 0..4 {
    let a, b = row r
    assert a == 5 * r && b == 5 * r + 4
  }
  let e0, e1 = row 4
  let l0, l1 = row 5
  assert e0 == 20 && e1 == 20 && l0 == 21 && l1 == 23
  assert edit.rowof 4 false == 0 && edit.rowof 5 false == 1 && edit.rowof 20 false == 4 && edit.rowof 21 false == 5 && edit.rowof 23 true == 5
  assert went page edit.KEY_UP 0 && sel 20 20 && went page edit.KEY_UP 0 && edit.ed.head > 15 && edit.ed.head <= 19 && edit.ed.goal > 0
  let x = edit.xat page (edit.headrow ()) edit.ed.head
  assert x > 0 && went page edit.KEY_DOWN 0 && sel 20 20 && went page edit.KEY_DOWN 0 && sel 23 23 && went page edit.KEY_DOWN 0 && sel 23 23
  assert went page edit.KEY_UP 0 && went page edit.KEY_UP 0 && went page edit.KEY_UP SHIFT && edit.ed.anchor > 15 && edit.ed.head > 10 && edit.ed.head <= 14
  assert went page edit.KEY_LEFT 0 && edit.ed.goal == -1 && edit.ed.head > 10
  assert went page edit.KEY_RIGHT META && sel 14 14 && went page edit.KEY_LEFT META && sel 10 10 && went page edit.KEY_END SHIFT && sel 10 14
  assert went page edit.KEY_UP META && sel 0 0 && went page edit.KEY_UP 0 && sel 0 0 && went page edit.KEY_DOWN (META | SHIFT) && sel 0 23
  assert went page edit.KEY_LEFT 0 && sel 0 0
  assert went page edit.KEY_ENTER 0 && edit.ed.len == 24 && page[0] == 10 && edit.ed.rows == 7 && sel 1 1
  assert went page edit.KEY_Z META && edit.ed.len == 23 && edit.ed.rows == 6 && page[0] == 97
  assert went page edit.KEY_ENTER SHIFT && edit.ed.len == 24 && went page edit.KEY_Z META && edit.ed.len == 23
  assert key page edit.KEY_ENTER META == edit.SUBMIT && key page edit.KEY_ENTER (META | SHIFT) == edit.PASS && edit.ed.len == 23
  edit.unbind (ref note)
  note.flags = ui.FIELD_MULTI | ui.FIELD_ENTER
  edit.bind (ref note) page coord
  assert edit.ed.rows == 6 && key page edit.KEY_ENTER 0 == edit.SUBMIT && key page edit.KEY_ENTER META == edit.SUBMIT && edit.ed.len == 23
  assert went page edit.KEY_ENTER SHIFT && edit.ed.len == 24 && went page edit.KEY_Z META && edit.ed.len == 23
  edit.press page (2 * 64) 34 1
  assert sel 10 10
  edit.drag page (2 * 64) 50
  assert sel 10 15
  edit.release ()
  edit.press page (2 * 64) 2 2
  assert sel 0 4
  edit.drag page (2 * 64) 18
  assert sel 0 9
  edit.drag page (2 * 64) 2
  assert sel 0 4
  edit.release ()
  edit.press page (2 * 64) 18 3
  assert sel 0 20
  edit.drag page (2 * 64) 82
  assert sel 0 23
  edit.drag page (2 * 64) 34
  assert sel 0 20
  edit.release ()
  edit.press page (2 * 64) 66 3
  assert sel 20 21
  edit.drag page (2 * 64) 2
  assert sel 21 0
  edit.drag page (2 * 64) 82
  assert sel 20 23
  edit.release ()
  edit.press page (2 * 64) 200 1
  assert sel 23 23
  edit.press page (2 * 64) (0 - 50) 1
  assert sel 0 0
  edit.release ()
  edit.ed.scrolly = 32
  edit.ed.pady = 4
  edit.press page (2 * 64) 6 1
  assert sel 10 10
  edit.release ()
  edit.ed.scrolly = 0
  edit.ed.pady = 0
  place (ref note) page 7 7
  assert went page edit.KEY_BACKSPACE META && edit.ed.len == 21 && sel 5 5 && went page edit.KEY_Z META && edit.ed.len == 23 && edit.ed.rows == 6
  assert went page edit.KEY_A META && edit.paste page "ab\n\ncd" 0 && edit.ed.rows == 3
  place (ref note) page 0 6
  let a0, b0, past0 = edit.rowsel page 0
  let a1, b1, past1 = edit.rowsel page 1
  let a2, b2, past2 = edit.rowsel page 2
  assert a0 == 0 && b0 == 2 && past0 && a1 == 3 && b1 == 3 && past1 && a2 == 4 && b2 == 6 && !past2
  place (ref note) page 3 1
  let a3, b3, past3 = edit.rowsel page 0
  let a4, b4, past4 = edit.rowsel page 1
  let a5, b5, past5 = edit.rowsel page 2
  assert a3 == 1 && b3 == 2 && past3 && b4 <= a4 && !past4 && b5 <= a5 && !past5
  assert went page edit.KEY_A META && edit.paste page "mmmmmmmmmmmmmmmmmmmm" 0 && edit.ed.rows >= 3
  let c0, cut = row 0
  let next, _ = row 1
  assert c0 == 0 && cut == next && cut > 2 && edit.rowof cut false == 1 && edit.rowof cut true == 0
  place (ref note) page cut cut
  assert !edit.ed.upstream && edit.headrow () == 1 && went page edit.KEY_UP 0 && edit.headrow () == 0
  assert went page edit.KEY_RIGHT META && sel cut cut && edit.ed.upstream && edit.headrow () == 0
  edit.unbind (ref note)
  assert note.upstream && note.caret == cut
  edit.bind (ref note) page coord
  assert edit.ed.upstream && edit.headrow () == 0 && went page edit.KEY_LEFT META && sel 0 0
  assert went page edit.KEY_END 0 && went page edit.KEY_RIGHT 0 && sel (cut + 1) (cut + 1) && !edit.ed.upstream && edit.headrow () == 1
  assert went page edit.KEY_HOME 0 && sel cut cut && !edit.ed.upstream && edit.headrow () == 1
  edit.press page (60 * 64 + 640) 2 1
  assert sel cut cut && edit.ed.upstream
  edit.release ()
  assert went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0 && edit.ed.rows == 1
  edit.unbind (ref note)
  note.flags = ui.FIELD_MULTI
  print "ui_edit: a field of many lines wrapped at its room, went up and down at one x, broke its line or submitted at Enter as it says, kept a caret at the end of a row cut inside a word, took a press by its rows, and said each row's part of a selection\n"
}

-- A row that ends at spaces leaves out those that do not fit, however
-- many they are. In a field as wide as "bbb", "bbb  ccc" is two rows
-- with no row of a space between them; in one as wide as "a bbb", "bbb"
-- stays on the first row; spaces that fit stay in the row but for the
-- last; and where no row may break after the spaces the next starts
-- there all the same. From a caret among the spaces past the edge, the
-- row's end is where it is and Ctrl-K has nothing to delete.
fn spaces = {
  use std.ui.edit
  gapped "bbb  ccc" "bbb" 0 3 5 8
  gapped "bbb   ccc" "bbb" 0 3 6 9
  gapped "a bbb  ccc" "a bbb" 0 5 7 10
  gapped "bbb  ccc" "bbb  cc" 0 4 5 8
  gapped "bbb     ccc" "bbb  " 0 5 8 11
  gapped "bbb    !" "bbb" 0 3 7 8
  roomy (ref note) page (std.ui.latin.width "bbb" coord)
  edit.bind (ref note) page coord
  assert edit.paste page "bbb    ccc" 0 && went page edit.KEY_UP META && sel 0 0
  for _ in 0..5 { assert went page edit.KEY_RIGHT 0 }
  assert sel 5 5 && key page edit.KEY_K CTRL == edit.QUIET && edit.ed.len == 10
  let _ = key page edit.KEY_END 0
  assert sel 5 5
  let _ = key page edit.KEY_END SHIFT
  assert sel 5 5 && went page edit.KEY_HOME 0 && sel 0 0 && went page edit.KEY_END 0 && sel 3 3
  assert went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0 && edit.ed.len == 0
  edit.unbind (ref note)
  print "ui_edit: a row that ended at several spaces left out those past its edge, with no row of spaces after it and no word that fit moved down, and the row's end and Ctrl-K never went back from a caret among them\n"
}

-- Text s, in a field of many lines as wide as sample is, is two rows:
-- bytes a0..b0 and a1..b1.
fn gapped s str, sample str, a0 int, b0 int, a1 int, b1 int = {
  use std.ui.edit
  roomy (ref note) page (std.ui.latin.width sample coord)
  edit.bind (ref note) page coord
  assert edit.paste page s 0 && edit.ed.rows == 2
  let c0, d0 = row 0
  let c1, d1 = row 1
  assert c0 == a0 && d0 == b0 && c1 == a1 && d1 == b1
  assert went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0 && edit.ed.len == 0
  edit.unbind (ref note)
}

-- More rows than a field has are not made: the last row runs to the
-- text's end, line feeds and all, and an edit keeps it so. The rows of
-- KEPT fields are kept, and a fifth takes the place of the one bound
-- longest ago: each is laid out for its own text when it is bound
-- again. A room that became another lays a field's rows out anew.
fn manyrows = {
  use std.ui.edit std.ui
  var lots = buffer byte
  for _ in 0..edit.ROWS + 999 { push lots 10 }
  push lots 0
  var f = ui.Field { flags = ui.FIELD_MULTI, len = lots.len - 1 }
  roomy (ref f) lots 60
  edit.bind (ref f) lots coord
  let last, end = row (edit.ROWS - 1)
  assert edit.ed.rows == edit.ROWS && last == edit.ROWS - 1 && end == lots.len - 1
  place (ref f) lots 0 0
  assert edit.paste lots "x" 0
  let again, end1 = row (edit.ROWS - 1)
  let first, firstend = row 0
  assert edit.ed.rows == edit.ROWS && again == edit.ROWS && end1 == lots.len && first == 0 && firstend == 1
  assert went lots edit.KEY_A META && went lots edit.KEY_BACKSPACE 0 && edit.ed.rows == 1 && edit.ed.len == 0 && lots[1] == 0 && lots[5000] == 0
  assert went lots edit.KEY_Z META && edit.ed.rows == edit.ROWS && edit.ed.len == lots.len && went lots edit.KEY_A META && went lots edit.KEY_BACKSPACE 0
  edit.unbind (ref f)
  clear ()
  for n in 0..4 {
    notes[n] = ui.Field { flags = ui.FIELD_MULTI }
    ui.describing = ui.describing + 1
    edit.bind (ref notes[n]) pages[n * 256..n * 256 + 256] coord
    for _ in 0..n + 1 { assert went pages[n * 256..n * 256 + 256] edit.KEY_ENTER 0 }
    assert edit.ed.rows == n + 2
    edit.unbind (ref notes[n])
  }
  ui.describing = ui.describing + 1
  edit.bind (ref note) page coord
  assert edit.ed.rows == 1 && edit.paste page "a\nb\nc\nd\ne\nf\ng" 0 && edit.ed.rows == 7
  edit.unbind (ref note)
  for n in 0..4 {
    ui.describing = ui.describing + 1
    edit.bind (ref notes[n]) pages[n * 256..n * 256 + 256] coord
    assert edit.ed.rows == n + 2 && edit.ed.len == n + 1
    edit.unbind (ref notes[n])
  }
  ui.describing = ui.describing + 1
  edit.bind (ref note) page coord
  assert edit.ed.rows == 7 && went page edit.KEY_A META && edit.paste page "aaaa bbbb cccc dddd" 0
  edit.unbind (ref note)
  roomy (ref note) page 60
  edit.bind (ref note) page coord
  assert edit.ed.rows == 4
  edit.unbind (ref note)
  assert edit.roomed note.id 200 0 && !edit.roomed note.id 200 0
  edit.bind (ref note) page coord
  assert edit.ed.rows == 1 && edit.ed.room == 200 * 64
  edit.unbind (ref note)
  assert !edit.roomed note.id 200 0 && (edit.wanted 987654).room == 0
  for n in 0..4 {
    edit.bind (ref notes[n]) pages[n * 256..n * 256 + 256] coord
    assert went pages[n * 256..n * 256 + 256] edit.KEY_A META && edit.paste pages[n * 256..n * 256 + 256] "aaaa bbbb cccc dddd" 0
    edit.unbind (ref notes[n])
    assert edit.roomed notes[n].id 60 0
  }
  assert edit.roomed note.id 60 0
  for _ in 0..2 {
    for n in 0..5 {
      ui.describing = ui.describing + 1
      if n < 4 then {
        edit.bind (ref notes[n]) pages[n * 256..n * 256 + 256] coord
        assert edit.ed.rows == 4 && edit.ed.room == 60 * 64
        edit.unbind (ref notes[n])
        assert !edit.roomed notes[n].id 60 0
      } else {
        edit.bind (ref note) page coord
        assert edit.ed.rows == 4 && edit.ed.room == 60 * 64
        edit.unbind (ref note)
        assert !edit.roomed note.id 60 0
      }
    }
  }
  print "ui_edit: 1049575 line feeds were 1048576 rows, the last with the rest, through an edit, and one undo brought all of them back; five fields of many lines were each laid out for their own text and, the fifth having taken the first's rows, for their own room, and a room that changed laid one out anew\n"
}

-- The nanoseconds a typed letter takes the engine in the field worked
-- on, the least of eight, each letter taken out again.
fn keytime t view byte -> int = {
  var least = 0
  for n in 0..8 {
    use std.ui.edit
    let t0 = cpuTicks ()
    let what = edit.key t edit.KEY_A 0 "a" 0
    let ns = (cpuTicks () - t0) * 1000000000 / cpuHz ()
    assert what == edit.CHANGED && went t edit.KEY_BACKSPACE 0
    if n == 0 || ns < least then least = ns
  }
  least
}

-- What a key costs. An edit lays out the paragraphs it is in and no
-- other (splice): in a text of 819 paragraphs a letter takes less than
-- an eighth of what laying out all of them does, in the last of them
-- and in the middle one, where the bytes and the rows after it move
-- too. The same bytes as one paragraph are the most a key costs a
-- field. A line has no rows to lay out: its shaping is its
-- description's (std.ui.latin.field).
fn costs = {
  use std.ui.edit std.ui
  begin (ref line) text "0123456789012345678901234567890123456789"
  let short = keytime text
  assert went text edit.KEY_A META && went text edit.KEY_BACKSPACE 0
  edit.unbind (ref line)
  for i in 0..65520 {
    huge[i] = byte (97 + i % 7)
    if i % 8 == 7 then huge[i] = 32
    if i % 80 == 79 then huge[i] = 10
  }
  roomy (ref tome) huge[0..65536] 400
  tome.len = 65520
  tome.caret = 65519
  tome.anchor = 65519
  tome.version = tome.version + 1
  ui.describing = ui.describing + 1
  var t0 = cpuTicks ()
  edit.bind (ref tome) huge[0..65536] coord
  let _ = edit.viewport huge[0..65536] 0 80
  let first = (cpuTicks () - t0) * 1000000 / cpuHz ()
  let cache = ref edit.laid[edit.ed.slot]
  assert cache.pending > 0 && edit.ed.rows > 819 && edit.ed.rows < edit.ROWS
  var shown = arr 6 edit.Row
  for i in 0..shown.len { shown[i] = edit.rowat i }
  let initial = cache.measuredbytes
  var slices = 0
  while cache.pending > 0 {
    edit.frameid = edit.frameid + 1
    edit.framebudget = edit.SLICE
    let _ = edit.viewport huge[0..65536] 0 80
    slices = slices + 1
    assert slices < 32
  }
  let exact = edit.ed.rows
  var tiled = arr 4096 edit.Row
  for i in 0..exact { tiled[i] = edit.rowat i }
  t0 = cpuTicks ()
  edit.wraps huge[0..65536]
  let all = (cpuTicks () - t0) * 1000000000 / cpuHz ()
  assert edit.ed.rows == exact && first * 1000 < all
  for i in 0..shown.len {
    let r = edit.rowat i
    assert !shown[i].pending && r.start == shown[i].start && r.end == shown[i].end
  }
  for i in 0..exact {
    let r = edit.rowat i
    assert r.start == tiled[i].start && r.end == tiled[i].end && !tiled[i].pending
  }
  print "ui_edit: first view " first " us, " initial " paragraph bytes, " slices " deferred frames; " exact " rows agree with full layout in " (all / 1000) " us\n"
  let atend = keytime huge[0..65536]
  place (ref tome) huge[0..65536] 32760 32760
  let within = keytime huge[0..65536]
  assert atend * 8 < all && within * 8 < all
  edit.unbind (ref tome)
  for i in 0..65520 { if huge[i] == 10 then huge[i] = 32 }
  tome.version = tome.version + 1
  edit.bind (ref tome) huge[0..65536] coord
  let _ = edit.viewport huge[0..65536] 0 80
  assert edit.ed.rows > 819 && edit.ed.rows < edit.ROWS
  let one = keytime huge[0..65536]
  edit.unbind (ref tome)
  print "ui_edit: a key took the engine " short " ns in a line of 40 bytes, " (atend / 1000) " us in the last of 819 paragraphs of 80 bytes and " (within / 1000) " us in the middle one, each less than an eighth of the " (all / 1000000) " ms that laying out all of them took; in one paragraph of as many it took " (one / 1000000) " ms\n"
}

-- Scroll into pending work, then let the rows above it settle. The
-- same source bytes stay at the same fractional row offset. With a
-- one-unit width, a view at the end finds the exact last row.
fn slices = {
  use std.ui.edit
  let bytes = huge[0..65536]
  roomy (ref tome) bytes 400
  for i in 0..65536 {
    bytes[i] = if i % 80 == 79 then 10 else if i % 13 == 12 then 32 else byte (97 + i % 7)
  }
  tome.len = bytes.len
  tome.version = tome.version + 1
  edit.bind (ref tome) bytes coord
  let _ = edit.viewport bytes 0 80
  var offset = edit.viewport bytes (380 * edit.LINE + 7) 80
  let anchor = edit.rowat (offset / edit.LINE)
  assert !anchor.pending && offset % edit.LINE == 7
  let cache = ref edit.laid[edit.ed.slot]
  assert cache.pending > 0
  for _ in 0..32 {
    if cache.pending == 0 then break
    edit.frameid = edit.frameid + 1
    edit.framebudget = edit.SLICE
    offset = edit.viewport bytes offset 80
    let top = edit.rowat (offset / edit.LINE)
    assert !top.pending && top.start == anchor.start && top.end == anchor.end && offset % edit.LINE == 7
  }
  assert cache.pending == 0
  edit.unbind (ref tome)
  assert edit.roomed tome.id 1 0
  edit.bind (ref tome) bytes coord
  var end = 0
  for _ in 0..64 {
    if end > 0 && end == edit.ed.rows * edit.LINE - 80 then break
    end = edit.viewport bytes (edit.ed.rows * edit.LINE - 80) 80
  }
  assert edit.ed.rows > 4096 && end == edit.ed.rows * edit.LINE - 80
  let tail = edit.rowat (edit.ed.rows - 1)
  assert !tail.pending && tail.end == u32 bytes.len
  edit.wraps bytes
  assert tail.start == (edit.rowat (edit.ed.rows - 1)).start
  edit.unbind (ref tome)
  print "ui_edit: scrolling into pending rows and measuring above them preserved the anchor and its fractional offset; the view at the end had the exact last row\n"
}

-- Frames until no row is an estimate, and the slowest of them in us.
fn settled t view byte -> int, int = {
  use std.ui.edit
  let cache = ref edit.laid[edit.ed.slot]
  var worst = 0
  var frames = 0
  while cache.pending > 0 {
    edit.frameid = edit.frameid + 1
    edit.framebudget = edit.SLICE
    let t0 = cpuTicks ()
    let _ = edit.viewport t 0 800
    worst = edit.most worst ((cpuTicks () - t0) * 1000000 / cpuHz ())
    frames = frames + 1
    assert frames < 1000
  }
  frames, worst
}

-- Byte i of a text of uneven lines.
fn sample i int -> byte = if i % 97 == 96 || i % 61 == 60 then 10 else if i % 13 == 12 then 32 else byte (97 + i % 7)

-- A text of a few MiB, far past what a short one reserves. Its rows tile it and
-- agree with a full layout, a second field's rows stay its own while the table
-- moves, a letter at either end costs little, and one undo brings back all.
-- A paragraph longer than a piece has no short row where two pieces meet.
fn large = {
  use std.ui.edit std.ui
  var bytes = buffer byte
  for i in 0..3000000 { push bytes (sample i) }
  let size = bytes.len
  for _ in 0..4096 { push bytes 0 }
  var f = ui.Field { flags = ui.FIELD_MULTI, len = size }
  ui.describing = ui.describing + 1
  roomy (ref f) bytes 400
  edit.bind (ref note) page coord
  let _ = edit.key page edit.KEY_A META "" 0
  assert edit.paste page "a\nb\nc" 0
  edit.unbind (ref note)
  var t0 = cpuTicks ()
  edit.bind (ref f) bytes coord
  let _ = edit.viewport bytes 0 800
  let opened = (cpuTicks () - t0) * 1000000 / cpuHz ()
  let cache = ref edit.laid[edit.ed.slot]
  assert cache.pending > 0 && edit.ed.rows > 37500
  let frames, worst = settled bytes
  var made = buffer edit.Row
  for i in 0..edit.ed.rows { push made (edit.rowat i) }
  t0 = cpuTicks ()
  edit.wraps bytes
  let all = (cpuTicks () - t0) * 1000 / cpuHz ()
  assert made.len == edit.ed.rows
  for i in 0..made.len {
    assert !made[i].pending && made[i].start == (edit.rowat i).start && made[i].end == (edit.rowat i).end
  }
  edit.unbind (ref f)
  f.version = f.version + 1
  edit.bind (ref f) bytes coord
  t0 = cpuTicks ()
  let _ = edit.viewport bytes (edit.ed.rows * edit.LINE) 800
  let low = edit.viewport bytes (edit.ed.rows * edit.LINE) 800
  let ended = (cpuTicks () - t0) * 1000000 / cpuHz ()
  let _, last = row (edit.ed.rows - 1)
  assert cache.pending > 0 && last == size && low + 800 >= edit.ed.rows * edit.LINE
  let _, _ = settled bytes
  edit.unbind (ref f)
  f.caret = 0
  f.anchor = 0
  edit.bind (ref f) bytes coord
  let front = keytime bytes
  edit.unbind (ref f)
  f.caret = size
  f.anchor = size
  edit.bind (ref f) bytes coord
  let back = keytime bytes
  assert went bytes edit.KEY_A META && went bytes edit.KEY_BACKSPACE 0 && edit.ed.len == 0 && edit.ed.rows == 1 && bytes[size - 1] == 0
  t0 = cpuTicks ()
  assert went bytes edit.KEY_Z META && edit.ed.len == size && sel 0 size
  let undid = (cpuTicks () - t0) * 1000000 / cpuHz ()
  assert cache.pending > 0
  let _, _ = settled bytes
  assert edit.ed.rows == made.len
  for i in 0..size { assert bytes[i] == sample i }
  edit.unbind (ref f)
  edit.bind (ref note) page coord
  let c, d = row 2
  assert edit.ed.rows == 3 && c == 4 && d == 5 && went page edit.KEY_A META && went page edit.KEY_BACKSPACE 0
  edit.unbind (ref note)
  clear ()
  for i in 0..200000 { bytes[i] = if i % 8 == 7 then 32 else 97 }
  f.len = 200000
  f.version = f.version + 1
  edit.bind (ref f) bytes coord
  edit.wraps bytes
  let _, across = row 0
  for i in 0..edit.ed.rows - 1 {
    let a, b = row i
    let next, _ = row (i + 1)
    assert a == i * (across + 1) && b == a + across && next == b + 1
  }
  let _, whole = row (edit.ed.rows - 1)
  assert whole == 200000
  edit.unbind (ref f)
  for i in 0..200 { bytes[70000 + i] = if i % 4 == 0 then 10 else 97 }
  for i in 0..70000 { bytes[i] = if i % 8 == 7 then 32 else 97 }
  f.len = 70200
  f.caret = 35000
  f.anchor = 35000
  f.version = f.version + 1
  edit.bind (ref f) bytes coord
  let _, _ = settled bytes
  edit.ed.scrolly = (edit.headrow () - 16) * edit.LINE
  let scrolled = edit.ed.scrolly
  for s in "a\n" {
    assert (if s == 10 then edit.key bytes edit.KEY_ENTER 0 "" 0 else edit.key bytes edit.KEY_A 0 "a" 0) == edit.CHANGED
    edit.headready bytes
    assert edit.ed.scrolly == scrolled
  }
  edit.unbind (ref f)
  let sign = "👍🏽"
  let count = (edit.PIECE + 9000) / sign.len
  roomy (ref f) bytes 150
  for lead in 1..40 {
    for i in 0..lead { bytes[i] = if i == lead - 1 then 32 else 97 }
    for i in 0..count { for j in 0..sign.len { bytes[lead + i * sign.len + j] = sign[j] } }
    f.len = lead + count * sign.len
    f.version = f.version + 1
    edit.bind (ref f) bytes coord
    edit.wraps bytes
    let fifth, sixth = row 5
    for i in 5..edit.ed.rows - 1 {
      let a, b = row i
      let next, _ = row (i + 1)
      assert (a - lead) % sign.len == 0 && next == b && b - a == sixth - fifth
    }
    edit.unbind (ref f)
  }
  assert made.len > 37500
  print "ui_edit: 3000000 bytes opened in " opened " us and settled in " frames " frames, the slowest " worst " us, as a full layout of " all " ms had them; its end came into view in " ended " us; a letter took " (front / 1000) " us at the start and " (back / 1000) " us at the end, and one undo brought all of it back in " undid " us; a paragraph of 200000 bytes had no short row, and no piece of one ended inside an emoji\n"
}

-- Four visible fields keep their unfinished work. A fifth can still
-- be edited while it uses the table that more fields share.
fn crowded = {
  use std.ui
  var fields = arr 5 ui.Field
  let bytes = huge[0..8192]
  for i in 0..bytes.len { bytes[i] = if i % 80 == 79 then 10 else 97 }
  ui.describing = ui.describing + 1
  for i in 0..fields.len {
    fields[i] = ui.Field { flags = ui.FIELD_MULTI, len = bytes.len - 1 }
    roomy (ref fields[i]) bytes 400
  }
  for frame in 0..16 {
    use std.ui.edit
    ui.describing = ui.describing + 1
    edit.frameid = edit.frameid + 1
    edit.framebudget = edit.SLICE
    edit.morelayout = false
    for i in 0..fields.len {
      edit.bind (ref fields[i]) bytes coord
      let _ = edit.viewport bytes 0 80
      if i < edit.KEPT then {
        assert edit.ed.slot < edit.KEPT
        if frame == 0 then assert edit.laid[edit.ed.slot].pending > 0
      } else {
        assert edit.ed.slot == edit.KEPT && edit.laid[edit.KEPT].pending == 0
        if frame == 0 then {
          assert edit.splice bytes edit.ed.len edit.ed.len "z"
          assert (edit.rowat (edit.ed.rows - 1)).end == u32 bytes.len
        }
      }
      edit.unbind (ref fields[i])
    }
    if !edit.morelayout then {
      assert frame > 0
      print "ui_edit: four large fields finished their slices with a fifth visible and editable\n"
      return
    }
  }
  panic "ui_edit: large fields kept requesting frames after their queues should have emptied\n"
}

-- Input and invalidation in a field whose paragraphs are two rows each.
fn positions = {
  use std.ui.edit std.ui
  let bytes = huge[0..8000]
  for i in 0..bytes.len { bytes[i] = if i % 80 == 79 then 10 else if i % 8 == 7 then 32 else 97 }
  var f = ui.Field { flags = ui.FIELD_MULTI, len = 7999 }
  ui.describing = ui.describing + 1
  roomy (ref f) bytes 400
  edit.bind (ref f) bytes coord
  edit.wraps bytes
  edit.laid[edit.ed.slot].pending = 0
  assert edit.ed.rows == 200
  let dragbyte = int (edit.rowat 31).start
  let visible = (edit.rowat 50).start
  edit.unbind (ref f)
  let _ = ui.set (ref f) bytes bytes[0..7999]
  let old = 50 * edit.LINE + 7
  edit.bindat (ref f) bytes coord old
  let off = edit.viewport bytes old 80
  assert (edit.rowat (off / edit.LINE)).start == visible && off % edit.LINE == 7
  edit.ed.scrolly = off
  edit.ed.anchor = 0
  edit.ed.head = 1
  let cache = ref edit.laid[edit.ed.slot]
  let pending = cache.pending
  assert pending > 0 && (edit.rowat 0).pending
  assert edit.key bytes edit.KEY_C edit.META "" 0 == edit.COPY
  assert edit.key bytes 999 0 "" 0 == edit.PASS
  assert cache.pending == pending && edit.ed.scrolly == off
  edit.unbind (ref f)
  f.version = f.version + 1
  edit.bind (ref f) bytes coord
  let _ = edit.viewport bytes 0 80
  assert (edit.rowat 31).pending
  edit.press bytes 0 0 1
  edit.drag bytes 0 (31 * edit.LINE)
  assert edit.ed.head == dragbyte
  edit.release ()
  let second = 193 * edit.LINE + 7
  assert edit.viewport bytes second 96 == second
  edit.unbind (ref f)
  edit.bind (ref f) bytes coord
  edit.wraps bytes
  edit.laid[edit.ed.slot].pending = 0
  edit.unbind (ref f)
  f.version = f.version + 1
  let near = 192 * edit.LINE + 7
  edit.bindat (ref f) bytes coord near
  assert edit.viewport bytes near 80 == near
  edit.unbind (ref f)
  assert edit.roomed f.id 1000 0
  edit.bind (ref f) bytes coord
  let nearend = 94 * edit.LINE + 7
  assert edit.viewport bytes nearend 80 == nearend && edit.ed.rows == 100
  edit.unbind (ref f)
  assert edit.roomed f.id 400 0
  f.len = 4159
  f.version = f.version + 1
  edit.bind (ref f) bytes coord
  edit.wraps bytes
  edit.laid[edit.ed.slot].pending = 0
  edit.unbind (ref f)
  f.version = f.version + 1
  let tail = 98 * edit.LINE + 7
  edit.bindat (ref f) bytes coord tail
  let restored = edit.viewport bytes tail 80
  assert (edit.rowat (restored / edit.LINE)).start == 49 * 80 && restored % edit.LINE == 7
  edit.unbind (ref f)
  print "ui_edit: resetting a scrolled field kept its top byte, copy left it still, a captured drag hit its exact row, and a near-bottom view kept its offset\n"
}

-- A field uses the same allowed boundary as a drawn paragraph when
-- its width has room for the hyphen and one more character.
fn linebreak = {
  use std.ui std.ui.edit
  var f = ui.Field { flags = ui.FIELD_MULTI }
  var bytes = arr 32 byte
  let value = "well-known"
  assert ui.set (ref f) bytes value
  var run = ui.latin.shaperun value coord
  let width = ui.latin.across (std.text.caretx (ref run) 6)
  roomy (ref f) bytes width
  edit.bind (ref f) bytes coord
  assert edit.ed.rows >= 2 && (edit.rowat 0).end == 5 && (edit.rowat 1).start == 5
  edit.unbind (ref f)
}

-- Program-written hard separators occupy bytes between rows. CR LF is one
-- caret step, including when editing creates or splits that pair.
fn separators = {
  use std.ui.edit std.ui
  let sample = "A\nB\r\ńC ́DE\n"
  var f = ui.Field { flags = ui.FIELD_MULTI }
  var bytes = arr 80 byte
  assert ui.set (ref f) bytes sample
  roomy (ref f) bytes 400
  f.caret = 4
  edit.bind (ref f) bytes coord
  assert edit.ed.rows == 6 && edit.ed.head == 5
  assert (edit.rowat 0).start == 0 && (edit.rowat 0).end == 1
  assert (edit.rowat 1).start == 2 && (edit.rowat 1).end == 3
  assert (edit.rowat 2).start == 5 && (edit.rowat 2).end == 8
  assert (edit.rowat 3).start == 11 && (edit.rowat 3).end == 14
  assert (edit.rowat 4).start == 16 && (edit.rowat 4).end == 17
  assert (edit.rowat 5).start == 18 && (edit.rowat 5).end == 18
  for i in 0..5 {
    let stop = int (edit.rowat i).end
    let next = int (edit.rowat (i + 1)).start
    assert edit.nextat bytes stop == next && edit.prevat bytes next == stop
    edit.ed.anchor = stop
    edit.ed.head = next
    let lo, hi, past = edit.rowsel bytes i
    assert lo == stop && hi == stop && past
  }
  assert edit.snap bytes 9 == 11 && edit.snap bytes 12 == 13
  assert edit.edit bytes 3 5 "" false 0
  assert edit.ed.rows == 5 && edit.undoes bytes false && edit.ed.rows == 6
  assert ui.latin.identical bytes[0..edit.ed.len] sample
  assert !edit.paste bytes " " 0 && !edit.paste bytes "" 0
  edit.unbind (ref f)
  assert ui.set (ref f) bytes "A\rX\nB"
  edit.bind (ref f) bytes coord
  assert edit.edit bytes 2 3 "" false 0
  assert edit.ed.rows == 2 && (edit.rowat 0).end == 1 && (edit.rowat 1).start == 3
  assert edit.undoes bytes false && edit.ed.rows == 3 && (edit.rowat 1).start == 2 && (edit.rowat 1).end == 3
  assert edit.undoes bytes true && edit.ed.rows == 2
  edit.unbind (ref f)
}

-- A direct write with mixed separators follows exactly the same row
-- boundaries as synchronous wrapping once the slices settle.
fn largeseparators = {
  use std.ui.edit std.ui
  var f = ui.Field { flags = ui.FIELD_MULTI }
  var bytes = arr 8192 byte
  let line = "garden path between two rows of trees\nA\r\ńB ́C"
  for _ in 0..120 {
    for b in line {
      bytes[f.len] = b
      f.len = f.len + 1
    }
  }
  assert f.len > edit.SLICE
  ui.describing = ui.describing + 1
  roomy (ref f) bytes 70
  edit.bind (ref f) bytes coord
  let cache = ref edit.laid[edit.ed.slot]
  assert cache.pending == 480 && edit.ed.rows == 481
  for _ in 0..8 {
    edit.frameid = edit.frameid + 1
    edit.framebudget = edit.SLICE
    let _ = edit.viewport bytes 0 80
    if cache.pending == 0 then break
  }
  assert cache.pending == 0 && edit.ed.rows > 481
  var sliced = buffer edit.Row
  for i in 0..edit.ed.rows { push sliced (edit.rowat i) }
  edit.wraps bytes
  assert sliced.len == edit.ed.rows
  for i in 0..edit.ed.rows {
    assert sliced[i].start == (edit.rowat i).start && sliced[i].end == (edit.rowat i).end
  }
  edit.unbind (ref f)
}
