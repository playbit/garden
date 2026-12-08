-- scenefield: the text fields' engine (std.scene.field) with no scene and
-- no display: edits, rows, words, keys, the pointer, undo. Then the
-- store's and the host's rules for what a client puts and does
-- (cell/scene.h, "Fields"), a record at a time: every byte of one is
-- the client's.
-- ./run.sh incognito=1 _build/tests/scenefield.g.bin
-- run: scenefield: edits, words, keys, undo by words and pauses, a limit, rows that wrap, the moves up and down, the pointer's caret, word and drag, what a draw asks, and a program's edit moved past later ones passed
-- run: scenefield: a field that names the colour font had a flag as one glyph of it, one stop wide, and without the name none
-- run: compositor: cell 0: an edit of field 1 dropped: its revision is too old to follow, or the field has no room
-- run: compositor: cell 0: text for field 1 dropped: not text the field holds, or more than it has room for
-- run: compositor: cell 0: a copy from field 1 dropped: the text before it is not read yet
-- run: scenefield: a field's node was refused for a flag, a row of no height, a limit past the most, padding its box has no room for, an em and a weight no glyph run has, a colour font its program did not send, and a ninth field; a put of a field kept its text and a node that was one no more lost it; a record was refused for a node that is no field, a part no text has, a revision the field never had, bytes that are no text and a size past the record's, and an edit too old, text past the limit and a copy before the last was read were dropped with a line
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
  assert !field.paste e "abc" t && said e "one xy" && field.paste e "ab" t && said e "one xyab"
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
  let none, _ = field.caret m
  assert none < 0
  f.anchor = 6
  f.head = 6
  let other, _ = field.caret m
  field.chosen[m / field.FIELDS] = m + 1
  field.keyscene = m / field.FIELDS
  let row, x64 = field.caret m
  field.keyscene = -1
  assert other < 0 && row == 2 && x64 == b2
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
  rules ()
}

resource NOTO_EMOJI "sys/noto-emoji.ttf" = v1 "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c" 5038236

-- A field whose node names the colour font (style's color) shapes with
-- that font's tables too, as the host has them for its scene
-- (field.faces): "a", the flag of two regional indicators, "b" is three
-- glyphs, the flag one of the colour font and as wide as that font's
-- glyphs are, the caret passes it in one step, and Backspace takes it
-- whole. Without the name the same text has no glyph of that font.
fn colour = {
  use std.scene.field std.text.noto std.text
  field.faces[0] = noto.open NOTO_EMOJI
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
  field.faces[0] = noto.Face { }
  field.clear 0
  print "scenefield: a field that names the colour font had a flag as one glyph of it, one stop wide, and without the name none\n"
}

-- A field's node as a client may put it.
fn fieldnode id u32 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Field, w = 100, h = 24, color = 0x3C00000000000000, em = 14, weight = u32 (std.text.variation.coord 500 + std.text.variation.ONE), line = 16, padx = 4, pady = 4 }

fn put n std.scene.Node -> std.scene.RefusalReason = std.scene.store.put 0 n "" 0 std.scene.NoReason

-- What the host makes of a FIELD record of client 0, whose bytes are s
-- and whose record says size bytes of body.
fn done d std.scene.FieldDone, s str, size int -> std.scene.RefusalReason = {
  var v = arr 256 byte
  store v 0 d
  for i in 0..s.len { v[std.scene.FIELD_BYTES + i] = s[i] }
  std.scene.host.applied 0 std.scene.host.RecordHead { kind = u32 std.scene.FieldOp } v 0 size
}

fn op verb std.scene.FieldVerb, revision u32, start u32, end u32, s str -> std.scene.RefusalReason = done std.scene.FieldDone { id = 1, verb = verb, revision = revision, start = start, end = end, size = u32 s.len } s (std.scene.FIELD_BYTES + s.len)

-- The node.
-- Its text is the node's while the node is a field.
-- The records.
-- The keys, and a text's telling.
fn rules = {
  use std.scene std.scene.field std.scene.store std.scene.host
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
  assert put n == scene.BadKind
  n = fieldnode 1
  n.limit = u32 (scene.FIELD_MAX + 1)
  assert put n == scene.BadKind
  n = fieldnode 1
  n.field = 16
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
  assert op scene.FieldEdit (field.fields[e].revision + 1) 0 0 "x" == scene.BadNumber
  var bad = arr 2 byte
  bad[0] = 0xC3
  bad[1] = 0x28
  assert op scene.FieldEdit field.fields[e].revision 0 0 bad == scene.BadText && op scene.FieldEdit field.fields[e].revision 0 0 "a\nb" == scene.BadText && said e "abc"
  let was = field.fields[e].revision
  assert op scene.FieldEdit was 1 2 "B" == scene.NoReason && said e "aBc"
  for _ in 0..field.LOG + 1 { assert field.set e 0 1 "a" }
  assert op scene.FieldEdit was 1 2 "X" == scene.NoReason && said e "aBc"
  assert op scene.FieldInsert 0 0 0 "123456" == scene.NoReason && said e "aBc"
  assert op scene.FieldInsert 0 0 0 "12345" == scene.NoReason && said e "aBc12345"
  assert op scene.FieldFocus 0 scene.FIELD_ALL 0 "" == scene.NoReason && field.chosen[0] - 1 == e && sel e 0 8
  let three = field.of 0 3
  assert done scene.FieldDone { id = 3, verb = scene.FieldBlur } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] - 1 == e
  assert done scene.FieldDone { id = 3, verb = scene.FieldFocus } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] - 1 == three && sel e 8 8
  assert done scene.FieldDone { id = 3, verb = scene.FieldBlur } "" scene.FIELD_BYTES == scene.NoReason && field.chosen[0] == 0
  assert op scene.FieldSubmit 0 0 0 "" == scene.NoReason
  let t = ref host.transfers[0]
  assert t.live && t.owed && t.node == 1 && t.what == scene.TEXT_SUBMIT && t.total == 8 && said e "aBc12345"
  assert op scene.FieldRead t.serial 0 0 "" == scene.BadId
  assert !host.take 0 e scene.TEXT_COPY 0 && host.take 0 e scene.TEXT_SUBMIT 0 && field.fields[e].asked
  print "scenefield: a field's node was refused for a flag, a row of no height, a limit past the most, padding its box has no room for, an em and a weight no glyph run has, a colour font its program did not send, and a ninth field; a put of a field kept its text and a node that was one no more lost it; a record was refused for a node that is no field, a part no text has, a revision the field never had, bytes that are no text and a size past the record's, and an edit too old, text past the limit and a copy before the last was read were dropped with a line\n"
}
