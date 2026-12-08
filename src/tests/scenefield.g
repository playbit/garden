-- scenefield: the text fields' engine (std.scene.field) with no scene and
-- no display: edits, rows, words, keys, the pointer, undo. Then the
-- store's and the host's rules for what a client puts and does
-- (cell/scene.h, "Fields"), a record at a time: every byte of one is
-- the client's.
-- ./run.sh incognito=1 _build/tests/scenefield.g.bin
-- run: scenefield: edits, words, keys, undo by words and pauses, a limit, rows that wrap, the moves up and down, the pointer's caret, word and drag, what a draw asks, and a program's edit moved past later ones passed
-- run: scenefield: a field that names the colour font had a flag as one glyph of it, one stop wide, and without the name none
-- run: scenefield: a drag went to the nearest edge and ended where its text became another, a refused edit kept what could be done again, 64 steps and their bytes were kept with the oldest gone first, text put into a field without the keys was no step, a caret left inside a grapheme went to its end, a program's edit kept the text in view, a text of more rows than a field has was laid out with the rest on its last, controls and line separators were no text, a secret field was one word and forgot its steps, what a program replaced kept what was typed into it since, after a selection was typed over too and as a model of 2,000 rounds of edits has it, a text longer than a limit put after it took only what cut it down, a paste longer than any field holds changed nothing, a field that went ended its drag, and Tab went by the frame's order
-- run: compositor: cell 0: an edit of field 1 dropped: its revision is too old to follow, its range was typed into in too many places since or is not on the text's code points, or the field has no room
-- run: compositor: cell 0: text for field 1 dropped: not text the field holds
-- run: compositor: cell 0: a copy from field 1 dropped: the text before it is not read yet
-- run: scenefield: a field's node was refused for a flag, a row of no height or too much, a limit past the most, padding its box has no room for, an em and a weight no glyph run has, a colour font its program did not send, and a ninth field; a put of a field kept its text and a node that was one no more lost it; a record was refused for a node that is no field, a part no text has, a revision the field never had, bytes that are no text and a size past the record's, and an edit too old, text that was none after what a field had room for and a copy before the last was read were dropped with a line; a word a verb does not read was refused, a field stayed of one line or of many and was no secret of many, a text was counted for its client alone and erased when its last part went and when the client did, a cut took its selection from a text past its limit, and the records and puts of one present were refused once they had a megabyte of text worked over, which eight puts of the longest text are not and a ring of edits to short lines is, a secret's dots counted as another field's shapes, one edit around eight runs typed since worked over no more than twenty of a field's most, an edit far from a selection's end counted the grapheme walked to bring that to an edge, a few bytes after letters and all of one of 60,001, and the display owner's own were not counted
fn said e int, s str -> bool = {
  use std.scene.field
  if field.fields[e].len != s.len then return false
  for i in 0..s.len { if field.text[e * field.TEXT + i] != s[i] then return false }
  true
}

-- The selection of field e is a..h.
fn sel e int, a int, h int -> bool = std.scene.field.fields[e].anchor == a && std.scene.field.fields[e].head == h

-- The keys of s typed into field e from time t, a character every gap
-- nanoseconds: lower-case letters, digits and the space.
fn typed e int, s str, t u64, gap u64 -> u64 = {
  var now = t
  for i in 0..s.len {
    use std.scene.field
    var code = u32 0
    for c in 2..58 { if field.character (u32 c) 0 == s[i] then code = u32 c }
    assert code != 0 && field.key e code 0 now == field.CHANGED
    now = now + gap
  }
  now
}

-- Left and Right, with a selection and without, by words, to the row's edges.
-- Word deletion takes what is between; each deletion is a step.
-- Typing is a step a word and its spaces, and a step after a pause.
-- A single line takes no line feed and drops a paste's; a limit refuses whole.
-- A base and its mark go as one, though the face has no glyph for the mark.
-- A multi-line field wraps at its width, and Up and Down keep their x.
-- The pointer: a caret, a word, all of it, and a drag by each.
-- What a draw asks: the rows that show, the selection's part of each
-- with a stub for a selected line feed, and the caret of the field
-- that has the keys.
-- A secret field's positions are its dots', its selection is neither
-- copied nor cut, and what is typed into it is no step to undo.
-- A program's edit made against an earlier revision is moved past
-- what was typed since: a clear of what it read leaves the rest, an
-- insertion goes where its place went, a range inside what an edit
-- took out is that edit's place, and a revision the field never had,
-- or one older than the edits kept, is refused.
fn main = {
  use std.scene.field std.text.variation std.text
  let e = field.make 0 7
  assert e == 0 && field.of 0 7 == 0 && field.make 0 7 == 0 && field.of 0 8 < 0
  field.style e 0 0 (variation.coord 500) 880 16 (200 * 64) 16 0 0 false
  assert field.edit e 0 0 "one,   two three" false 0
  assert said e "one,   two three" && sel e 16 16 && field.fields[e].rows == 1
  assert field.wordend e 0 == 3 && field.wordend e 3 == 10 && field.wordstart e 10 == 7 && field.wordstart e 7 == 0
  assert field.undoes e false && said e "" && field.undoes e true && said e "one,   two three"
  assert field.key e field.KEY_LEFT 0 0 == field.CHANGED && sel e 15 15
  assert field.key e field.KEY_LEFT field.SHIFT 0 == field.CHANGED && sel e 15 14
  assert field.key e field.KEY_LEFT 0 0 == field.CHANGED && sel e 14 14
  assert field.key e field.KEY_LEFT field.ALT 0 == field.CHANGED && sel e 11 11
  assert field.key e field.KEY_LEFT (field.ALT | field.SHIFT) 0 == field.CHANGED && sel e 11 7
  assert field.key e field.KEY_RIGHT field.ALT 0 == field.CHANGED && sel e 11 11
  assert field.key e field.KEY_LEFT field.META 0 == field.CHANGED && sel e 0 0
  assert field.key e field.KEY_RIGHT (field.META | field.SHIFT) 0 == field.CHANGED && sel e 0 16
  assert field.key e field.KEY_E field.CTRL 0 == field.CHANGED && sel e 16 16
  assert field.key e field.KEY_A field.CTRL 0 == field.CHANGED && sel e 0 0
  assert field.key e field.KEY_END 0 0 == field.CHANGED && sel e 16 16
  assert field.key e field.KEY_BACKSPACE field.ALT 0 == field.CHANGED && said e "one,   two "
  assert field.key e field.KEY_BACKSPACE field.ALT 0 == field.CHANGED && said e "one,   "
  assert field.key e field.KEY_Z field.META 0 == field.CHANGED && said e "one,   two " && sel e 11 11
  assert field.key e field.KEY_Z (field.META | field.SHIFT) 0 == field.CHANGED && said e "one,   "
  assert field.key e field.KEY_A field.META 0 == field.CHANGED && sel e 0 7
  assert field.key e field.KEY_C field.META 0 == field.COPY && field.key e field.KEY_X field.META 0 == field.CUT
  assert field.key e field.KEY_BACKSPACE 0 0 == field.CHANGED && said e "" && field.key e field.KEY_BACKSPACE 0 0 == field.QUIET
  assert field.key e field.KEY_C field.META 0 == field.QUIET && field.key e field.KEY_V field.META 0 == field.PASTE
  assert field.key e field.KEY_TAB 0 0 == field.PASS && field.key e field.KEY_ESC 0 0 == field.PASS && field.key e field.KEY_ENTER 0 0 == field.SUBMIT
  let ms = u64 1000000
  var t = typed e "one two" (1000 * ms) (10 * ms)
  t = typed e "three" (t + 450 * ms) (10 * ms)
  assert said e "one twothree"
  assert field.key e field.KEY_Z field.META t == field.CHANGED && said e "one two"
  assert field.key e field.KEY_Z field.META t == field.CHANGED && said e "one "
  assert field.key e field.KEY_Z field.META t == field.CHANGED && said e ""
  assert field.key e field.KEY_Z field.META t == field.CHANGED && said e "one,   " && sel e 0 7
  assert field.key e field.KEY_Z (field.META | field.SHIFT) t == field.CHANGED && said e "" && sel e 0 0
  assert field.key e field.KEY_Z (field.META | field.SHIFT) t == field.CHANGED && said e "one "
  assert !field.edit e 0 0 "a\nb" false 0 && field.paste e "x\r\ny" t && said e "one xy"
  field.style e 0 8 (variation.coord 500) 880 16 (200 * 64) 16 0 0 false
  assert field.paste e "abc" t && said e "one xyab" && field.paste e "c" t && said e "one xyab"
  field.style e 0 0 (variation.coord 500) 880 16 (200 * 64) 16 0 0 false
  assert field.key e field.KEY_A field.META t == field.CHANGED && field.paste e "x⃗" t && said e "x⃗" && sel e 4 4
  assert field.key e field.KEY_LEFT 0 t == field.CHANGED && sel e 0 0 && field.key e field.KEY_DELETE 0 t == field.CHANGED && said e ""
  field.drop e
  assert field.of 0 7 < 0
  let m = field.make 1 3
  assert m == field.FIELDS
  field.style m field.MULTI 0 (variation.coord 500) 880 16 (60 * 64) 48 0 0 false
  assert field.paste m "aaaa bbbb cccc dddd\n\nxy" 0
  let f = ref field.fields[m]
  assert f.rows >= 4 && int field.rows[m * field.ROWS].start == 0 && int field.rows[m * field.ROWS + 1].start == int field.rows[m * field.ROWS].end + 1
  let last = f.rows - 1
  assert int field.rows[m * field.ROWS + last].start == 21 && int field.rows[m * field.ROWS + last - 1].start == 20 && int field.rows[m * field.ROWS + last - 1].end == 20
  assert sel m 23 23 && f.scrolly == f.rows * 16 - 48
  assert field.key m field.KEY_UP 0 0 == field.CHANGED && sel m 20 20
  assert field.key m field.KEY_UP 0 0 == field.CHANGED && f.head > int field.rows[m * field.ROWS + last - 2].start && f.head <= 19
  let x = field.xat m (field.headrow m) f.head
  assert field.key m field.KEY_DOWN 0 0 == field.CHANGED && sel m 20 20 && field.key m field.KEY_DOWN 0 0 == field.CHANGED && sel m 23 23
  assert field.key m field.KEY_DOWN 0 0 == field.CHANGED && sel m 23 23 && field.key m field.KEY_UP field.META 0 == field.CHANGED && sel m 0 0 && f.scrolly == 0
  assert x > 0 && field.key m field.KEY_ENTER 0 0 == field.CHANGED && f.len == 24 && field.text[m * field.TEXT] == 10
  assert field.key m field.KEY_Z field.META 0 == field.CHANGED && f.len == 23
  field.style m (field.MULTI | field.ENTER) 0 (variation.coord 500) 880 16 (60 * 64) 48 0 0 false
  assert field.key m field.KEY_ENTER 0 0 == field.SUBMIT && field.key m field.KEY_ENTER field.SHIFT 0 == field.CHANGED && f.len == 24
  assert field.key m field.KEY_Z field.META 0 == field.CHANGED && f.len == 23
  field.press m (2 * 64) 2 1 false
  assert sel m 0 0
  field.press m (2 * 64) 2 2 false
  assert sel m 0 4
  field.drag m (2 * 64) 18
  assert f.anchor == 0 && f.head == int field.rows[m * field.ROWS + 1].end
  field.drag m (2 * 64) 2
  assert sel m 0 4
  field.release ()
  field.press m (2 * 64) 2 3 false
  assert sel m 0 23
  field.release ()
  field.press m (2 * 64) 200 1 false
  assert sel m 23 23
  field.press m (2 * 64) 2 1 true
  assert f.scrolly == (last - 2) * 16 && sel m 23 (int field.rows[m * field.ROWS + last - 2].start)
  field.release ()
  field.blur m
  assert f.anchor == f.head && f.head == int field.rows[m * field.ROWS + last - 2].start
  field.empty m
  assert f.len == 0 && f.rows == 1 && field.height m == 16
  field.style m field.MULTI 0 (variation.coord 500) 880 16 (60 * 64) 48 0 0 false
  assert field.set m 0 0 "ab\n\ncd" && f.rows == 3 && field.baseline m == 13 * 64
  let first, end = field.shows m
  assert first == 0 && end == 3
  var ab = text.shape "ab" (variation.coord 500)
  var cd = text.shape "cd" (variation.coord 500)
  f.anchor = 0
  f.head = 6
  var r0 = field.rowrun m 0
  let a0, b0 = field.selected m 0 (ref r0)
  assert a0 == 0 && b0 == field.to64 m ab.advance + field.STUB && ab.advance > 0
  var r1 = field.rowrun m 1
  let a1, b1 = field.selected m 1 (ref r1)
  assert a1 == 0 && b1 == field.STUB
  var r2 = field.rowrun m 2
  let a2, b2 = field.selected m 2 (ref r2)
  assert a2 == 0 && b2 == field.to64 m cd.advance
  f.anchor = 1
  f.head = 3
  var r3 = field.rowrun m 0
  let a3, b3 = field.selected m 0 (ref r3)
  assert a3 == field.to64 m (text.caretx (ref ab) 1) && a3 > 0 && b3 == b0
  var r4 = field.rowrun m 1
  let a4, b4 = field.selected m 1 (ref r4)
  assert b4 <= a4
  field.chosen[m / field.FIELDS] = m + 1
  field.keyscene = m / field.FIELDS
  assert field.caret m 0 (ref r3) < 0 && field.caret m 1 (ref r4) < 0
  f.anchor = 6
  f.head = 6
  field.keyscene = -1
  assert field.caret m 2 (ref r2) < 0
  field.keyscene = m / field.FIELDS
  assert field.caret m 2 (ref r2) == b2 && field.caret m 0 (ref r3) < 0
  field.keyscene = -1
  f.scrolly = 20
  let first1, end1 = field.shows m
  assert first1 == 1 && end1 == 3
  let s = field.make 0 9
  field.style s field.SECRET 0 (variation.coord 500) 880 16 (200 * 64) 16 0 0 false
  assert s >= 0 && field.set s 0 0 "abc"
  var none0 = field.rowrun s 0
  assert none0.glyphs.len == 0 && field.x64 s 0 (ref none0) 3 == field.to64 s (3 * field.DOT) && field.x64 s 0 (ref none0) 0 == 0
  let _ = typed s "xy" 0 0
  assert field.fields[s].len == 5 && field.key s field.KEY_A field.META 0 == field.CHANGED && sel s 0 5
  assert field.key s field.KEY_C field.META 0 == field.QUIET && field.key s field.KEY_X field.META 0 == field.QUIET
  assert field.key s field.KEY_Z field.META 0 == field.QUIET && field.fields[s].len == 5
  let g = field.make 0 10
  field.style g 0 0 (variation.coord 500) 880 16 (400 * 64) 16 0 0 false
  assert g >= 0 && field.set g 0 0 "hello"
  let read = field.fields[g].revision
  let _ = typed g " you" 0 0
  assert said g "hello you" && field.amend g read 0 5 "" && said g " you" && sel g 4 4
  let then1 = field.fields[g].revision
  assert field.set g 0 0 "ab" && field.amend g then1 1 1 "X" && said g "ab Xyou"
  let then2 = field.fields[g].revision
  assert field.set g 1 4 "" && said g "ayou" && field.amend g then2 2 4 "Q" && said g "aQyou"
  assert !field.amend g (field.fields[g].revision + 1) 0 0 "z" && !field.amend g read 0 100 "" && said g "aQyou"
  let old = field.fields[g].revision
  for _ in 0..field.LOG { assert field.set g 0 0 "." }
  assert field.amend g old 1 1 "!" && field.set g 0 0 "." && !field.amend g old 1 1 "!" && field.amend g old 0 0 "!"
  assert field.set g 0 field.fields[g].len "é" && !field.amend g field.fields[g].revision 1 1 "x" && field.amend g field.fields[g].revision 2 2 "x"
  field.clear 1
  assert field.of 1 3 < 0
  print "scenefield: edits, words, keys, undo by words and pauses, a limit, rows that wrap, the moves up and down, the pointer's caret, word and drag, what a draw asks, and a program's edit moved past later ones passed\n"
  colour ()
  mended ()
  rules ()
}

resource NOTO_EMOJI "sys/noto-emoji.ttf" = v1 "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c" 5038236

-- A field whose node names the colour font (style's color) shapes with
-- that font's tables too, once the scene's program sent the font
-- (field.face, field.sent): "a", the flag of two regional indicators,
-- "b" is three glyphs, the flag one of the colour font and as wide as
-- that font's glyphs are, the caret passes it in one step, and
-- Backspace takes it whole. Without the name the same text has no glyph
-- of that font, and with it none while its program has not sent the
-- font.
fn colour = {
  use std.scene.field std.text std.text.noto
  field.face = noto.open NOTO_EMOJI
  field.faced = true
  field.sent[0] = true
  let c = field.make 0 12
  field.style c 0 0 (text.variation.coord 500) 880 16 (400 * 64) 16 0 0 true
  var s = buffer byte
  push s 97
  for i in 0..2 {
    push s 0xF0
    push s 0x9F
    push s 0x87
    push s (if i == 0 then 0xAA else 0xA8)
  }
  push s 98
  assert field.set c 0 0 s[0..s.len] && field.fields[c].len == 10 && field.fields[c].rows == 1
  let run = field.rowrun c 0
  assert run.glyphs.len == 3 && !run.glyphs[0].emoji && run.glyphs[1].emoji && !run.glyphs[2].emoji && run.glyphs[1].cluster == 1 && run.glyphs[2].cluster == 9
  assert field.xat c 0 9 - field.xat c 0 1 == noto.ADVANCE * text.face.units / noto.UNITS
  assert sel c 10 10 && field.key c field.KEY_LEFT 0 0 == field.CHANGED && sel c 9 9 && field.key c field.KEY_LEFT 0 0 == field.CHANGED && sel c 1 1
  assert field.key c field.KEY_RIGHT 0 0 == field.CHANGED && sel c 9 9 && field.key c field.KEY_BACKSPACE 0 0 == field.CHANGED && said c "ab"
  assert field.key c field.KEY_Z field.META 0 == field.CHANGED && field.fields[c].len == 10
  field.style c 0 0 (text.variation.coord 500) 880 16 (400 * 64) 16 0 0 false
  let plain = field.rowrun c 0
  for g in plain.glyphs { assert !g.emoji }
  field.sent[0] = false
  field.style c 0 0 (text.variation.coord 500) 880 16 (400 * 64) 16 0 0 true
  let unsent = field.rowrun c 0
  for g in unsent.glyphs { assert !g.emoji }
  field.clear 0
  print "scenefield: a field that names the colour font had a flag as one glyph of it, one stop wide, and without the name none\n"
}

-- What became of the first review of the engine, each with what holds
-- now. A drag goes to the edge nearest the pointer, so a wobble selects
-- nothing; after a third press all stays selected; a press under a
-- single line's row is on that row; a drag is of the field its press
-- was on, and ends when that field's text becomes another.
-- A paste the field does not take leaves the steps that can be done
-- again; nothing pasted is no step; text put into a field that has
-- neither the keys nor the steps is no step and leaves them.
-- STEPS steps are kept and UNDO bytes of them, the oldest going first,
-- and a typed character joins its step though the bytes were full.
-- A field that becomes SECRET forgets its steps, is one word, and what
-- held its bytes for a moment is erased.
-- A caret an edit left inside a grapheme goes to its end.
-- A typed line scrolls to its caret, and a program's edit keeps the
-- text in view; the wheel moves a multi-line field's rows to their
-- ends and no further.
-- A text of more rows than ROWS has them all, the last holding the
-- rest, and takes an edit.
-- Controls of the second block and the line separators are no text.
-- A program's edit against an earlier revision keeps what was put
-- inside its range since, in up to ISLANDS places.
-- Tab's order is the frame's.
fn mended = {
  use std.scene.field
  let coord = std.text.variation.coord 500
  let ms = u64 1000000
  let a = field.make 2 1
  let f = ref field.fields[a]
  field.style a 0 0 coord 880 16 (200 * 64) 16 0 4 false
  field.chosen[2] = a + 1
  field.keyscene = 2
  assert field.paste a "abcdef" 0 && said a "abcdef" && field.steps == 1 && field.undoof == a && field.pasted[0] == 0
  let x1 = field.to64 a (field.xat a 0 1)
  let x2 = field.to64 a (field.xat a 0 2)
  let x3 = field.to64 a (field.xat a 0 3)
  field.press a (x2 + 1) 6 1 false
  assert sel a 2 2
  field.drag a (x2 + (x3 - x2) / 4) 6
  assert sel a 2 2
  field.drag a (x3 - (x3 - x2) / 4) 6
  assert sel a 2 3
  field.drag a (x1 + 1) 6
  assert sel a 2 1
  field.release ()
  field.press a x2 22 1 false
  assert sel a 2 2
  field.release ()
  field.press a x2 6 3 false
  assert sel a 0 6
  field.drag a x1 6
  assert sel a 0 6
  field.release ()
  let b = field.make 2 2
  field.style b 0 0 coord 880 16 (200 * 64) 16 0 0 false
  field.press a (field.to64 a (field.xat a 0 6) + 64) 6 1 false
  assert sel a 6 6 && field.dragging == 1 && field.dragof == a
  field.drag b 0 2
  assert sel b 0 0 && sel a 6 6 && field.undone[0] == 97 && field.reach == 6
  assert field.set a 0 6 "x" && field.dragging == 0 && sel a 1 1 && field.steps == 0 && field.undone[0] == 0 && field.reach == 0
  field.drag a 0 6
  assert sel a 1 1 && field.text[a * field.TEXT + 1] == 0 && field.text[a * field.TEXT + 5] == 0 && field.scratch[0] == 0
  field.release ()
  field.style a 0 8 coord 880 16 (200 * 64) 16 0 4 false
  assert field.paste a "ab" 0 && field.paste a "cd" 0 && said a "xabcd" && field.steps == 2
  assert field.undoes a false && said a "xab" && field.done == 1 && field.steps == 2
  assert !field.paste a "0\0" 0 && field.steps == 2 && field.undoes a true && said a "xabcd"
  assert field.paste a "" 0 && field.paste a "\r" 0 && field.steps == 2 && field.done == 2
  let o = field.make 3 1
  field.style o 0 0 coord 880 16 (200 * 64) 16 0 0 false
  assert field.paste o "zz" 0 && said o "zz" && sel o 2 2 && field.undoof == a && field.steps == 2
  field.style a 0 0 coord 880 16 (200 * 64) 16 0 4 false
  for _ in 0..70 { assert field.paste a "ab" 0 }
  assert field.steps == field.STEPS && field.done == field.STEPS && f.len == 145
  for _ in 0..field.STEPS { assert field.undoes a false }
  assert !field.undoes a false && f.len == 145 - 2 * field.STEPS
  var big = buffer byte
  for i in 0..65000 { push big (byte (97 + i % 26)) }
  field.selectall a
  assert field.paste a big[0..65000] 0 && f.len == 65000 && field.steps == 1
  field.selectall a
  assert field.paste a big[0..1000] 0 && f.len == 1000 && field.steps == 2
  var t = 1000 * ms
  for _ in 0..10 { t = typed a "xxxxxxxxxx" t (10 * ms) }
  assert f.len == 1100 && field.steps == 2 && field.undo[1].typed && field.undo[1].put == 100 && field.one[0] == 0
  assert field.undoes a false && f.len == 1000 && field.undoes a false && f.len == 65000 && field.text[a * field.TEXT + 64999] == 122 && !field.undoes a false
  assert field.undoes a true && field.steps == 2 && field.reach > 66000 && field.undone[0] == 97
  field.style a field.SECRET 0 coord 880 16 (200 * 64) 16 0 4 false
  assert field.steps == 0 && field.reach == 0 && field.undone[0] == 0 && field.undone[66000] == 0 && !field.undoes a false
  assert field.set a 0 f.len "one two" && field.wordend a 0 == 7 && field.wordstart a 7 == 0
  let w0, w1 = field.wordat a 5
  assert w0 == 0 && w1 == 7
  field.press a 64 6 2 false
  assert sel a 0 7
  field.release ()
  let x = field.make 2 3
  field.style x 0 0 coord 880 16 (200 * 64) 16 0 0 false
  var mark = arr 2 byte
  mark[0] = 0xCC
  mark[1] = 0x81
  assert field.set x 0 0 mark && sel x 2 2 && field.key x field.KEY_HOME 0 0 == field.CHANGED && sel x 0 0
  let _ = typed x "a" 0 0
  assert sel x 3 3 && field.set x 0 3 "" && field.set x 0 0 mark
  field.move x 0 false
  assert sel x 0 0 && field.set x 0 0 "b" && sel x 3 3
  let g = field.make 2 4
  field.style g 0 0 coord 880 16 (40 * 64) 16 0 0 false
  let _ = typed g "abcdefghijklmnopqrstuvwxyz" 0 0
  let wide = field.to64 g (field.xat g 0 26)
  assert wide > 40 * 64 && field.fields[g].scrollx == wide + 64 - 40 * 64
  assert field.key g field.KEY_HOME 0 0 == field.CHANGED && field.fields[g].scrollx == 0 && field.key g field.KEY_END 0 0 == field.CHANGED && field.fields[g].scrollx == wide + 64 - 40 * 64
  assert field.set g 0 26 "ab" && field.fields[g].scrollx == 0
  let m = field.make 2 5
  field.style m field.MULTI 0 coord 880 16 (60 * 64) 48 0 0 false
  assert field.paste m "0\n1\n2\n3\n4\n5\n6\n7\n8\n9" 0 && field.fields[m].rows == 10 && field.fields[m].scrolly == 112
  assert !field.wheels m true && field.wheels m false && !field.wheel m 16 && field.wheel m (-1000) && field.fields[m].scrolly == 0
  assert field.wheels m true && !field.wheels m false && field.wheel m 40 && field.fields[m].scrolly == 40 && !field.wheels g true && !field.wheels g false
  assert field.wheel m 1000 && field.fields[m].scrolly == 112 && field.set m 0 field.fields[m].len "x" && field.fields[m].rows == 1 && field.fields[m].scrolly == 0
  let w = field.make 2 6
  let wf = ref field.fields[w]
  field.style w field.MULTI 0 coord 880 16 (400 * 64) 48 0 0 false
  var words = buffer byte
  for i in 0..65000 { push words (if i % 3 == 2 then 32 else 97) }
  assert field.set w 0 0 words[0..65000] && wf.rows > 500 && wf.rows < field.ROWS
  field.style w field.MULTI 0 coord 880 16 (20 * 64) 48 0 0 false
  assert wf.rows == field.ROWS && int field.rows[w * field.ROWS].start == 0 && int field.rows[w * field.ROWS + field.ROWS - 1].end == 65000
  for i in 0..field.ROWS - 1 {
    let gap = int field.rows[w * field.ROWS + i + 1].start - int field.rows[w * field.ROWS + i].end
    assert gap == 0 || gap == 1
  }
  assert field.set w 65000 65000 "b" && wf.rows == field.ROWS && int field.rows[w * field.ROWS + field.ROWS - 1].end == 65001
  assert field.set w 0 0 "b" && wf.len == 65002 && wf.rows == field.ROWS && int field.rows[w * field.ROWS + field.ROWS - 1].end == 65002
  var c1 = arr 2 byte
  c1[0] = 0xC2
  c1[1] = 0x80
  assert !field.holds a c1
  c1[1] = 0x9B
  assert !field.holds a c1
  c1[1] = 0xA0
  assert field.holds a c1
  var sep = arr 3 byte
  sep[0] = 0xE2
  sep[1] = 0x80
  sep[2] = 0xA8
  assert !field.holds m sep
  sep[2] = 0xA9
  assert !field.holds m sep
  var ctl = arr 1 byte
  ctl[0] = 9
  assert field.holds a ctl
  ctl[0] = 127
  assert !field.holds a ctl
  ctl[0] = 10
  assert !field.holds a ctl && field.holds m ctl
  let y = field.make 2 7
  field.style y 0 0 coord 880 16 (400 * 64) 16 0 0 false
  assert field.set y 0 0 "hello world"
  var read = field.fields[y].revision
  assert field.set y 2 2 "X" && field.set y 3 3 "Y" && field.amend y read 0 5 "bye" && said y "byeXY world"
  read = field.fields[y].revision
  assert field.set y 0 0 "<" && field.set y 4 4 ">" && field.amend y read 0 3 "Q" && said y "Q<>XY world"
  read = field.fields[y].revision
  assert field.set y 1 1 "zz" && field.set y 1 3 "" && field.amend y read 0 3 "" && said y "XY world"
  assert field.set y 0 field.fields[y].len "0123456789abcdefghij"
  read = field.fields[y].revision
  for i in 0..8 { assert field.set y (18 - 2 * i) (18 - 2 * i) "X" }
  assert field.amend y read 0 20 "!" && said y "!XXXXXXXX"
  assert field.set y 0 field.fields[y].len "0123456789abcdefghij"
  read = field.fields[y].revision
  for i in 0..9 { assert field.set y (18 - 2 * i) (18 - 2 * i) "X" }
  assert !field.amend y read 0 20 "!" && field.fields[y].len == 29
  assert field.set y 0 field.fields[y].len "ABCDEFGHIJ"
  read = field.fields[y].revision
  assert field.set y 5 5 "xy" && field.set y 3 6 "q" && field.set y 3 3 "z" && field.set y 4 7 "w" && said y "ABCzwGHIJ"
  assert field.amend y read 5 10 "!" && said y "ABCzw!"
  model y
  assert field.set y 0 field.fields[y].len "0123456789" && field.scratch[0] == 0 && field.scratch[9] == 0
  field.style y 0 5 coord 880 16 (300 * 64) 16 0 0 false
  assert field.fields[y].limit == 5 && field.scratch[0] == 0 && field.scratch[9] == 0 && said y "0123456789"
  read = field.fields[y].revision
  assert !field.set y 0 1 "x" && !field.amend y read 0 2 "zz" && field.set y 9 10 "" && field.amend y read 0 2 "" && said y "2345678"
  assert !field.set y 0 0 "x" && field.set y 0 2 "" && field.set y 0 1 "x" && said y "x5678" && !field.set y 0 0 "x"
  for i in 0..long.len { long[i] = 97 }
  assert !field.paste y long 0 && field.paste y long[0..65536] 0 && said y "x5678" && field.pasted[0] == 0
  field.fields[y].anchor = 1
  field.fields[y].head = 3
  assert field.paste y "aé" 0 && said y "xa78" && sel y 2 2 && field.pasted[0] == 0 && field.pasted[2] == 0
  assert field.paste y "éé" 0 && said y "xa78" && sel y 2 2 && field.pasted[0] == 0
  assert field.paste y "bc" 0 && said y "xab78" && sel y 3 3
  field.fields[y].anchor = 0
  assert field.paste y "wxyz" 0 && said y "wxy78" && field.paste y "" 0 && said y "wxy78"
  field.style y 0 0 coord 880 16 (400 * 64) 16 0 0 false
  let y1 = field.to64 y (field.xat y 0 1)
  field.press y (y1 + 1) 6 1 false
  assert field.dragging != 0 && field.dragof == y
  field.drop y
  assert field.dragging == 0 && field.text[y * field.TEXT] == 0 && field.of 2 7 < 0
  assert field.frame == 0 && field.fields[b].shown == 0 && field.tab a false < 0 && field.tab a true < 0
  field.frame = 7
  field.fields[a].shown = 7
  field.fields[a].order = 5
  field.fields[b].shown = 7
  field.fields[b].order = 9
  field.fields[x].shown = 7
  field.fields[x].order = 2
  field.fields[o].shown = 7
  field.fields[o].order = 6
  assert field.tab a false == b && field.tab b false == x && field.tab x false == a && field.tab a true == x && field.tab x true == b && field.tab b true == a
  field.fields[b].shown = 6
  assert field.tab a false == x && field.tab x true == a
  field.fields[x].shown = 6
  assert field.tab a false < 0 && field.tab o false < 0
  field.frame = 0
  field.keyscene = -1
  field.clear 2
  field.clear 3
  assert field.chosen[2] == 0 && field.undoof < 0
  print "scenefield: a drag went to the nearest edge and ended where its text became another, a refused edit kept what could be done again, 64 steps and their bytes were kept with the oldest gone first, text put into a field without the keys was no step, a caret left inside a grapheme went to its end, a program's edit kept the text in view, a text of more rows than a field has was laid out with the rest on its last, controls and line separators were no text, a secret field was one word and forgot its steps, what a program replaced kept what was typed into it since, after a selection was typed over too and as a model of 2,000 rounds of edits has it, a text longer than a limit put after it took only what cut it down, a paste longer than any field holds changed nothing, a field that went ended its drag, and Tab went by the frame's order\n"
}

-- A text longer than any field holds.
global long arr 65537 byte = arr 65537 byte

-- What the model's bytes were at the revision an edit is made against,
-- each by its place then, -1 for one put in since; what the text is to
-- be without the range's bytes; and the bytes of one edit.
global origin arr 512 int = arr 512 int

global want arr 512 byte = arr 512 byte
global some arr 4 byte = arr 4 byte
global seed u64 = 99172645463325211

fn rnd n int -> int = {
  seed = seed ^ seed << 13
  seed = seed ^ seed >> 7
  seed = seed ^ seed << 17
  int ((seed >> 20) % u64 n)
}

-- field.amend against a model, in field e: up to eleven edits of the
-- alphabets since a revision, insertions, deletions and bytes put in place of
-- others, then an edit of a range of the text as it was at that
-- revision. Every byte of the range that is still there is gone, every
-- other byte is there in its order, those put in since too, and the
-- edit's own bytes are together.
fn model e int = {
  use std.scene.field
  let f = ref field.fields[e]
  var kept = 0
  var refused = 0
  for _ in 0..2000 {
    assert field.set e 0 f.len "" && field.set e 0 0 "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    let len0 = f.len
    for i in 0..len0 { origin[i] = i }
    let revision = f.revision
    let edits = rnd 12
    for _ in 0..edits {
      let lo = rnd (f.len + 1)
      let hi = lo + (if rnd 3 == 0 then 0 else rnd (field.least 6 (f.len - lo + 1)))
      let n = if hi > lo && rnd 3 == 0 then 0 else 1 + rnd 3
      for i in 0..n { some[i] = byte (48 + rnd 10) }
      let length = f.len
      assert field.set e lo hi some[0..n]
      let delta = n - (hi - lo)
      if delta > 0 then {
        var j = length
        while j > hi {
          j = j - 1
          origin[j + delta] = origin[j]
        }
      } else {
        for j in hi..length { origin[j + delta] = origin[j] }
      }
      for i in 0..n { origin[lo + i] = -1 }
    }
    let lo = rnd (len0 + 1)
    let hi = lo + rnd (len0 - lo + 1)
    let n = rnd 4
    var w = 0
    var inside = false
    for i in 0..f.len {
      if origin[i] >= lo && origin[i] < hi then continue
      if origin[i] < 0 && i > 0 && i + 1 < f.len && origin[i - 1] >= lo && origin[i - 1] < hi then inside = true
      want[w] = field.text[e * field.TEXT + i]
      w = w + 1
    }
    let length = f.len
    if !field.amend e revision lo hi "####"[0..n] then {
      assert f.len == length
      refused = refused + 1
      continue
    }
    assert f.len == w + n
    if inside then kept = kept + 1
    var g = 0
    var first = -1
    var last = -1
    for i in 0..f.len {
      let b = field.text[e * field.TEXT + i]
      if b == 35 then {
        if first < 0 then first = i
        last = i
        continue
      }
      assert g < w && want[g] == b
      g = g + 1
    }
    assert g == w && (n == 0 || last - first + 1 == n)
  }
  assert kept > 500 && refused < 20
  assert field.set e 0 f.len ""
}

-- A field's node as a client may put it.
fn fieldnode id u32 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Field, w = 100, h = 24, color = 0x3C00000000000000, em = 14, weight = u32 (std.text.variation.coord 500 + std.text.variation.ONE), line = 16, padx = 4, pady = 4 }

fn put n std.scene.Node -> std.scene.RefusalReason = std.scene.store.put 0 n "" 0 std.scene.NoReason

-- What the host makes of a FIELD record of client 0, whose bytes are s
-- and whose record says size bytes of body.
fn done d std.scene.FieldDone, s str, size int -> std.scene.RefusalReason = {
  std.scene.field.work = 0
  more d s size
}

-- The same as one more record of the present the last was of: what
-- that one had worked over counts against this one.
fn more d std.scene.FieldDone, s str, size int -> std.scene.RefusalReason = {
  use std.scene.host
  var v = arr 256 byte
  store v 0 d
  for i in 0..s.len { v[std.scene.FIELD_BYTES + i] = s[i] }
  let reason = host.applied 0 host.RecordHead { kind = u32 std.scene.FieldOp } v 0 size
  assert host.given[0] == 0 && host.given[s.len / 2] == 0
  reason
}

-- What the host makes of a put of node n that is a record of client
-- 0's ring, in the present the last record was of.
fn putmore n std.scene.Node -> std.scene.RefusalReason = {
  var v = arr 256 byte
  store v 0 n
  std.scene.host.applied 0 std.scene.host.RecordHead { kind = u32 std.scene.NodePut } v 0 std.scene.NODE_BYTES
}

fn op verb std.scene.FieldVerb, revision u32, start u32, end u32, s str -> std.scene.RefusalReason = done std.scene.FieldDone { id = 1, verb = verb, revision = revision, start = start, end = end, size = u32 s.len } s (std.scene.FIELD_BYTES + s.len)

-- The node.
-- Its text is the node's while the node is a field.
-- The records.
-- The keys, and a text's telling.
fn rules = {
  use std.scene std.scene.field std.scene.host std.scene.store
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
  field.clear 0
  var n = fieldnode 1
  n.flags = scene.NODE_INPUT
  assert put n == scene.BadKind
  n = fieldnode 1
  n.line = 0
  assert put n == scene.BadNumber
  n.line = 1025
  assert put n == scene.BadNumber
  n = fieldnode 1
  n.limit = u32 (scene.FIELD_MAX + 1)
  assert put n == scene.BadNumber
  n = fieldnode 1
  n.field = 16
  assert put n == scene.BadKind
  n.field = scene.FIELD_SECRET | scene.FIELD_MULTI
  assert put n == scene.BadKind
  n = fieldnode 1
  n.w = 8
  assert put n == scene.BadNumber
  n = fieldnode 1
  n.pady = 12
  assert put n == scene.BadNumber
  n = fieldnode 1
  n.em = 0
  assert put n == scene.BadSource
  n = fieldnode 1
  n.weight = u32 (2 * std.text.variation.ONE + 1)
  assert put n == scene.BadSource && field.of 0 1 < 0
  n = fieldnode 1
  n.resource = std.text.noto.name ()
  assert put n == scene.BadResource && field.of 0 1 < 0
  for id in 1..9 { assert put (fieldnode (u32 id)) == scene.NoReason }
  assert put (fieldnode 9) == scene.BadFull && field.of 0 9 < 0 && store.nodeof 0 9 < 0
  let e = field.of 0 1
  assert e >= 0 && field.paste e "abc" 0
  n = fieldnode 1
  n.x = 50
  n.limit = 8
  assert put n == scene.NoReason && field.of 0 1 == e && said e "abc" && field.fields[e].limit == 8
  n.field = scene.FIELD_MULTI
  assert put n == scene.BadKind && said e "abc" && field.fields[e].flags & field.MULTI == 0
  var box = scene.Node { id = 2, kind = scene.Box, w = 10, h = 10 }
  let two = field.of 0 2
  assert two >= 0 && field.paste two "gone" 0 && put box == scene.NoReason && field.of 0 2 < 0 && field.text[two * field.TEXT] == 0
  assert put (fieldnode 9) == scene.NoReason && store.delete 0 9 && field.of 0 9 < 0
  assert put (fieldnode 9) == scene.NoReason && put scene.Node { id = 10, kind = scene.Box, parent = 9, w = 4, h = 4 } == scene.NoReason
  assert put scene.Node { id = 11, kind = scene.Group } == scene.NoReason && store.delete 0 9 && field.of 0 9 < 0 && store.nodeof 0 10 < 0 && store.nodeof 0 11 >= 0 && store.delete 0 11
  assert done scene.FieldDone { id = 2, verb = scene.FieldFocus } "" scene.FIELD_BYTES == scene.BadId
  assert done scene.FieldDone { id = 77, verb = scene.FieldInsert } "" scene.FIELD_BYTES == scene.BadId
  assert done scene.FieldDone { id = 1, verb = scene.FieldInsert, size = 8 } "12345678" (scene.FIELD_BYTES + 7) == scene.BadText
  assert done scene.FieldDone { id = 1, verb = scene.FieldInsert } "" (scene.FIELD_BYTES - 4) == scene.BadText
  assert op scene.FieldRead 0 0 0 "" == scene.BadId
  assert op scene.FieldEdit (field.fields[e].revision + 1) 0 0 "x" == scene.BadNumber && op scene.FieldEdit field.fields[e].revision 2 1 "x" == scene.BadNumber && op scene.FieldEdit field.fields[e].revision 1 0 "x" == scene.BadNumber && said e "abc"
  assert op scene.FieldFocus 1 0 0 "" == scene.BadNumber && op scene.FieldFocus 0 7 0 "" == scene.BadNumber && op scene.FieldBlur 0 1 0 "" == scene.BadNumber && op scene.FieldSubmit 0 0 1 "" == scene.BadNumber
  assert op scene.FieldInsert 1 0 0 "x" == scene.BadNumber && op scene.FieldInsert 0 1 0 "x" == scene.BadNumber && op scene.FieldRead 0 0 1 "" == scene.BadNumber
  assert done scene.FieldDone { id = 1, verb = scene.FieldFocus, size = 1 } "x" (scene.FIELD_BYTES + 1) == scene.BadNumber && said e "abc" && field.chosen[0] == 0
  var bad = arr 2 byte
  bad[0] = 0xC3
  bad[1] = 0x28
  assert op scene.FieldEdit field.fields[e].revision 0 0 bad == scene.BadText && op scene.FieldEdit field.fields[e].revision 0 0 "a\nb" == scene.BadText && said e "abc"
  let was = field.fields[e].revision
  assert op scene.FieldEdit was 1 2 "B" == scene.NoReason && said e "aBc"
  for _ in 0..field.LOG + 1 { assert field.set e 0 1 "a" }
  assert op scene.FieldEdit was 1 2 "X" == scene.NoReason && said e "aBc"
  assert op scene.FieldInsert 0 0 0 "123456" == scene.NoReason && said e "aBc12345"
  assert op scene.FieldInsert 0 0 0 "6" == scene.NoReason && said e "aBc12345"
  assert op scene.FieldFocus 0 scene.FIELD_ALL 0 "" == scene.NoReason && field.chosen[0] - 1 == e && sel e 0 8
  var tail = arr 10 byte
  for i in 0..9 { tail[i] = byte (49 + i) }
  tail[9] = 1
  assert op scene.FieldInsert 0 0 0 tail[0..10] == scene.NoReason && said e "aBc12345" && sel e 0 8
  let three = field.of 0 3
  assert done scene.FieldDone { id = 3, verb = scene.FieldBlur } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] - 1 == e
  assert done scene.FieldDone { id = 3, verb = scene.FieldFocus } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] - 1 == three && sel e 8 8
  assert done scene.FieldDone { id = 3, verb = scene.FieldBlur } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] == 0
  assert op scene.FieldSubmit 0 0 0 "" == scene.NoReason
  let t = ref host.transfers[0]
  assert t.live && t.owed && t.node == 1 && t.what == scene.TEXT_SUBMIT && t.total == 8 && said e "aBc12345"
  assert op scene.FieldRead t.serial 0 0 "" == scene.BadId
  assert !host.take 0 e scene.TEXT_COPY 0 && host.take 0 e scene.TEXT_SUBMIT 0 && field.fields[e].asked
  assert host.taken[0] == 97 && host.taken[7] == 53
  host.untake 0
  assert !host.transfers[0].live && host.taken[0] == 0 && host.taken[7] == 0
  assert host.take 0 e scene.TEXT_COPY 0 && host.transfers[0].serial == 1 && host.transfers[0].total == 0
  host.fieldtold 0 0
  assert host.transfers[0].live && host.transfers[0].serial == 2 && host.transfers[0].total == 8 && !field.fields[e].asked
  assert host.taken[0] == 97 && host.taken[7] == 53
  host.fieldtold 0 0
  assert !host.transfers[0].live && host.taken[0] == 0 && host.taken[7] == 0
  n = fieldnode 1
  n.x = 50
  n.limit = 4
  assert put n == scene.NoReason && said e "aBc12345" && op scene.FieldFocus 0 scene.FIELD_ALL 0 "" == scene.NoReason && sel e 0 8
  field.fields[e].anchor = 6
  assert host.take 0 e scene.TEXT_CUT 0 && said e "aBc123" && host.transfers[0].total == 2
  host.fieldtold 0 0
  assert !host.transfers[0].live
  let four = field.of 0 4
  assert four >= 0 && field.set four 0 0 long[0..60000]
  let stale = field.fields[four].revision
  let one = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = stale, end = 1, size = 1 }
  assert done one "b" (scene.FIELD_BYTES + 1) == scene.NoReason && field.work > 60000
  var took = 1
  while took < 40 && more one "b" (scene.FIELD_BYTES + 1) == scene.NoReason { took = took + 1 }
  assert took <= 10 && field.work > scene.FIELD_WORK && field.fields[four].len == 60000 + took - 1
  assert more scene.FieldDone { id = 4, verb = scene.FieldFocus } "" scene.FIELD_BYTES == scene.BadFull && field.chosen[0] - 1 != four
  assert more scene.FieldDone { id = 4, verb = scene.FieldRead } "" scene.FIELD_BYTES == scene.BadId
  var wide = fieldnode 4
  wide.w = 120
  assert putmore wide == scene.BadFull && field.fields[four].room == 92 * 64
  assert host.fielddone 0 scene.FieldDone { id = 4, verb = scene.FieldBlur } "" == scene.NoReason && put (fieldnode 4) == scene.NoReason
  assert done scene.FieldDone { id = 4, verb = scene.FieldFocus } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] - 1 == four
  assert field.set four 0 field.fields[four].len long[0..65536]
  field.work = 0
  var puts = 0
  while puts < 40 && putmore wide == scene.NoReason {
    puts = puts + 1
    wide.w = if puts % 2 == 0 then 120 else 110
  }
  assert puts >= 8 && puts <= 10 && field.work > scene.FIELD_WORK
  field.work = 0
  assert putmore wide == scene.NoReason
  wide.field = scene.FIELD_SECRET
  field.work = 0
  puts = 0
  while puts < 40 && putmore wide == scene.NoReason {
    puts = puts + 1
    wide.w = if puts % 2 == 0 then 120 else 110
  }
  assert puts >= 8 && puts <= 10 && field.work > scene.FIELD_WORK
  field.work = 0
  puts = 0
  var spent = false
  while puts < 40 && !spent {
    let d = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = field.fields[four].revision, end = 1, size = 1 }
    if more d "b" (scene.FIELD_BYTES + 1) == scene.NoReason then puts = puts + 1 else spent = true
  }
  assert puts >= 1 && puts <= 10 && field.work > scene.FIELD_WORK
  let all = scene.FieldDone { id = 4, verb = scene.FieldFocus, start = scene.FIELD_ALL }
  field.work = 0
  puts = 0
  while puts < 40 && more all "" scene.FIELD_BYTES == scene.NoReason { puts = puts + 1 }
  assert puts >= 1 && puts <= 10 && field.work > scene.FIELD_WORK
  assert store.delete 0 4 && field.text[four * field.TEXT] == 0
  var lines = fieldnode 4
  lines.field = scene.FIELD_MULTI
  lines.h = 104
  lines.w = 300
  for i in 0..60000 { if i % 16 == 15 then long[i] = 10 }
  assert put lines == scene.NoReason && field.set (field.of 0 4) 0 0 long[0..60000]
  for i in 0..60000 { long[i] = 97 }
  let short = field.of 0 4
  field.work = 0
  var moved = 0
  var full = false
  while moved < 21800 && !full {
    let d = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = field.fields[short].revision, end = 1, size = 1 }
    if more d "b" (scene.FIELD_BYTES + 1) == scene.NoReason then moved = moved + 1 else full = true
  }
  assert moved > 1000 && moved < 8000 && field.work > scene.FIELD_WORK && field.fields[short].rows == 3751
  assert store.delete 0 4
  lines.w = 100
  assert put lines == scene.NoReason && field.set (field.of 0 4) 0 0 "012345678"
  let isles = field.of 0 4
  let before = field.fields[isles].revision
  for i in 0..8 { assert field.set isles (8 - i) (8 - i) long[0..8000] }
  let around = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = before, end = 9, size = 1 }
  assert done around "#" (scene.FIELD_BYTES + 1) == scene.NoReason && field.fields[isles].len == 64001 && field.fields[isles].rows == field.ROWS
  assert field.work > scene.FIELD_WORK && field.work <= (field.ISLANDS + 2) * 2 * field.TEXT
  assert store.delete 0 4
  assert put lines == scene.NoReason && field.set (field.of 0 4) 0 0 "\ny"
  let ends = field.of 0 4
  assert done scene.FieldDone { id = 4, verb = scene.FieldFocus, start = scene.FIELD_ALL } "" scene.FIELD_BYTES == scene.NoReason && sel ends 0 2
  for i in 0..30000 {
    long[2 * i] = 0xC3
    long[2 * i + 1] = 0xA9
  }
  assert field.set ends 0 0 long[0..60000] && sel ends 60000 60002
  for i in 0..60000 { long[i] = 97 }
  let last = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = field.fields[ends].revision, start = 60001, end = 60002, size = 1 }
  assert done last "z" (scene.FIELD_BYTES + 1) == scene.NoReason && field.work < 1024 && sel ends 60000 60002 && field.fields[ends].len == 60002
  assert store.delete 0 4
  assert put lines == scene.NoReason && field.set (field.of 0 4) 0 0 "\ny"
  let marks = field.of 0 4
  assert done scene.FieldDone { id = 4, verb = scene.FieldFocus, start = scene.FIELD_ALL } "" scene.FIELD_BYTES == scene.NoReason && sel marks 0 2
  for i in 0..30000 {
    long[1 + 2 * i] = 0xCC
    long[2 + 2 * i] = 0x81
  }
  assert field.set marks 0 0 long[0..60001] && sel marks 60001 60003
  for i in 0..60001 { long[i] = 97 }
  let after = scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = field.fields[marks].revision, start = 60002, end = 60003, size = 1 }
  assert done after "z" (scene.FIELD_BYTES + 1) == scene.NoReason && field.work >= 4 * 60001 && sel marks 60001 60003 && field.fields[marks].len == 60003
  assert store.delete 0 4
  let far = field.make 1 1
  assert far == field.FIELDS && host.take 1 far scene.TEXT_SUBMIT 0 && host.transfers[1].serial == 1 && host.transfers[0].serial == 3
  host.untake 1
  host.untake 0
  field.clear 1
  print "scenefield: a field's node was refused for a flag, a row of no height or too much, a limit past the most, padding its box has no room for, an em and a weight no glyph run has, a colour font its program did not send, and a ninth field; a put of a field kept its text and a node that was one no more lost it; a record was refused for a node that is no field, a part no text has, a revision the field never had, bytes that are no text and a size past the record's, and an edit too old, text that was none after what a field had room for and a copy before the last was read were dropped with a line; a word a verb does not read was refused, a field stayed of one line or of many and was no secret of many, a text was counted for its client alone and erased when its last part went and when the client did, a cut took its selection from a text past its limit, and the records and puts of one present were refused once they had a megabyte of text worked over, which eight puts of the longest text are not and a ring of edits to short lines is, a secret's dots counted as another field's shapes, one edit around eight runs typed since worked over no more than twenty of a field's most, an edit far from a selection's end counted the grapheme walked to bring that to an edge, a few bytes after letters and all of one of 60,001, and the display owner's own were not counted\n"
}
