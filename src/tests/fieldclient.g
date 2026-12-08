-- tests.fieldclient: what a client hears of its text fields (cell/scene.h,
-- "Fields"), which the compositor holds, edits and draws. A client of
-- the compositor with a box, a field of one line that a submit empties
-- and a field of three rows that wraps, driven by tests/fieldclient.input:
--   ./run.sh incognito=1 compositor=0 gpu=2 input=tests/fieldclient.input \
--     _build/apps/compositor.g.bin _build/tests/fieldclient.g.bin _build/apps/gpu.bin
-- It checks every message but a pointer's move against the script's, in
-- order, and the text of each submit, copy and cut, and ends at the
-- last of them. A character typed is no message: a field says when it
-- gets or loses the keys, when its text is none or some, and when its
-- rows are more or fewer.
-- run: fieldclient: 20 characters typed into two fields were 6 messages, each where a field's text began or its rows grew; Tab, a paste's key and Command went on to the program; a submit emptied its field into a message, a copy and a cut said the selection, the program's text went in beside a later one, a press on the box left its field the keys, 5016 bytes came in two parts, and a submit asked for meanwhile came after them
type Heard = rec
  what int,
  node int,
  a int,
  b int

global wants buffer 64 Heard = buffer 64 Heard
global seen int = 0

const SAID int = 1
const TEXT int = 2
const KEYDOWN int = 3
const KEYUP int = 4
const ENTER int = 5
const LEAVE int = 6
const DOWN int = 7
const UP int = 8

-- A field said: its node, 1 for text and 0 for none, and twice its
-- rows' height in units, one more when it has the keys; a height the
-- script does not say is ANY.
const KEYS int = 1

const ANY int = -1

fn want what int, node int, a int, b int = { push wants Heard { what, node, a, b } }

-- What the script's lines have the client hear. What a field says is
-- told once a turn of the compositor, after that turn's keys and
-- buttons, so the script leaves 300 ms wherever the order would be
-- another were two lines read in one turn. A press on the padding of
-- the field of one line gives it the keys. h is its first character, and i after it is
-- no message. Tab is not the field's. Enter submits "hi", and the field
-- is empty. a, b. Command goes on to the program. With A, all is
-- selected; with C, the selection is said; with X, said and gone. With
-- V the key goes on, and the program puts "paste" in, hears the field
-- has text, puts "X" after it and "!" where the text ended when it
-- heard, which is before the X, and submits. The keys' releases. A
-- press on the field of three rows takes the keys from the first.
-- Three words of four wrap twice. Enter is a line feed there, a fourth
-- row. Command with Enter submits, and the text stays. Onto the box. A
-- press there leaves the field the keys, and a letter typed after it is
-- the field's, with no message. At a second press the program takes the
-- keys from the field. A key is then the box's; the
-- program gives the first field the keys, puts 5,000 bytes before the
-- second's text and submits that, and puts a letter in the first and
-- submits that too, in one present: it reads the second's text in two
-- parts, hears the first's after them, emptied, and takes the keys from
-- it.
fn script = {
  use std.scene
  want SAID 2 0 (32 + KEYS)
  want SAID 2 1 (32 + KEYS)
  want KEYDOWN 2 15 0
  want KEYUP 2 15 0
  want TEXT 2 (int scene.TEXT_SUBMIT) 2
  want SAID 2 0 (32 + KEYS)
  want SAID 2 1 (32 + KEYS)
  want KEYDOWN 2 125 0
  want TEXT 2 (int scene.TEXT_COPY) 2
  want TEXT 2 (int scene.TEXT_CUT) 2
  want SAID 2 0 (32 + KEYS)
  want KEYDOWN 2 47 0
  want SAID 2 1 (32 + KEYS)
  want TEXT 2 (int scene.TEXT_SUBMIT) 7
  want SAID 2 0 (32 + KEYS)
  want KEYUP 2 47 0
  want KEYUP 2 125 0
  want SAID 2 0 32
  want SAID 3 0 (32 + KEYS)
  want SAID 3 1 (32 + KEYS)
  want SAID 3 1 (64 + KEYS)
  want SAID 3 1 (96 + KEYS)
  want SAID 3 1 (128 + KEYS)
  want KEYDOWN 3 125 0
  want TEXT 3 (int scene.TEXT_SUBMIT) 15
  want KEYUP 3 125 0
  want ENTER 1 0 0
  want DOWN 1 0 0
  want UP 1 0 0
  want DOWN 1 0 0
  want SAID 3 1 128
  want UP 1 0 0
  want KEYDOWN 1 30 0
  want KEYUP 1 30 0
  want SAID 2 0 (32 + KEYS)
  want SAID 2 1 (32 + KEYS)
  want SAID 3 1 ANY
  want TEXT 3 (int scene.TEXT_SUBMIT) 5016
  want TEXT 2 (int scene.TEXT_SUBMIT) 1
  want SAID 2 0 (32 + KEYS)
  want SAID 2 0 32
}

-- The texts the client is told, in order.
const TOLD int = 7

global texts int = 0
global got arr 8192 byte = arr 8192 byte
global big arr 5000 byte = arr 5000 byte

-- The characters the script types, and the messages they are: the
-- script's, which heard holds the client to.
const TYPED int = 20

const SAIDS int = 6

-- The revision the first field said when the program's text was in it.
global pasted u32 = 0

-- The presses on the box so far.
global downs int = 0

fn main = {
  use std.scene
  script ()
  for i in 0..big.len { big[i] = byte (48 + i % 10) }
  let mem = try memcreate scene.RING_SIZE
  let bytes = try map mem
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some mem)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "fieldclient: FAILED: opening the scene\n"
  scene.put bytes scene.Node { id = 1, kind = scene.Box, w = 300, h = 300, color = 0x3C003C003C003C00, flags = scene.NODE_INPUT } ""
  scene.put bytes scene.Node { id = 2, kind = scene.Field, order = 1, x = 14, y = 16, w = 212, h = 24, padx = 6, pady = 4, color = 0x3C00000000000000, bordercolor = 0x3C003C0030003000, em = 13.75, weight = 16384, field = scene.FIELD_TAKE, line = 16 } ""
  scene.put bytes scene.Node { id = 4, parent = 2, kind = scene.Box, w = 40, h = 16, color = 0x3C00300030003000 } ""
  scene.put bytes scene.Node { id = 3, kind = scene.Field, order = 2, x = 20, y = 60, w = 60, h = 48, color = 0x3C00000000000000, bordercolor = 0x3C003C0030003000, em = 13.75, weight = 16384, field = scene.FIELD_MULTI, line = 16 } ""
  loop {
    try send out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = try recv inbox
      if let kind = scene.kind m then {
        if kind == scene.MsgFrame then {
          scene.tail = int (try decode scene.Frame m).tail
          break
        }
        if kind == scene.MsgRefused then panic "fieldclient: FAILED: a record was refused\n"
        if kind == scene.MsgPointer then {
          let p = try decode scene.Pointer m
          if p.what == scene.PointerEnter then heard ENTER (int p.node) 0 0
          if p.what == scene.PointerLeave then heard LEAVE (int p.node) 0 0
          if p.what == scene.PointerDown then {
            heard DOWN (int p.node) 0 0
            downs = downs + 1
            if downs == 2 then act bytes scene.FieldDone { id = 3, verb = scene.FieldBlur } ""
          }
          if p.what == scene.PointerUp then heard UP (int p.node) 0 0
        }
        if kind == scene.MsgKey then {
          let k = try decode scene.Key m
          if k.value == scene.KeyDown then heard KEYDOWN (int k.node) (int k.code) 0
          if k.value == scene.KeyUp then heard KEYUP (int k.node) (int k.code) 0
          if k.value == scene.KeyDown && k.code == 47 then act bytes scene.FieldDone { id = 2, verb = scene.FieldInsert } "paste"
          if k.value == scene.KeyUp && k.code == 30 then act bytes scene.FieldDone { id = 2, verb = scene.FieldFocus, start = scene.FIELD_ALL } ""
        }
        if kind == scene.MsgField then {
          let f = try decode scene.FieldSaid m
          let keys = if f.flags & scene.FIELD_KEYS != 0 then KEYS else 0
          let nth = seen
          heard SAID (int f.node) (if f.len > 0 then 1 else 0) (int (f.height * 2) + keys)
          if nth == 12 then {
            pasted = f.revision
            act bytes scene.FieldDone { id = 2, verb = scene.FieldInsert } "X"
            act bytes scene.FieldDone { id = 2, verb = scene.FieldEdit, revision = pasted, start = 5, end = 5 } "!"
            act bytes scene.FieldDone { id = 2, verb = scene.FieldSubmit } ""
          }
          if nth == 34 then {
            act bytes scene.FieldDone { id = 3, verb = scene.FieldEdit } big[0..big.len]
            act bytes scene.FieldDone { id = 3, verb = scene.FieldSubmit } ""
            act bytes scene.FieldDone { id = 2, verb = scene.FieldInsert } "z"
            act bytes scene.FieldDone { id = 2, verb = scene.FieldSubmit } ""
          }
          if nth == 39 then act bytes scene.FieldDone { id = 2, verb = scene.FieldBlur } ""
        }
        if kind == scene.MsgText then {
          let t = try decode scene.TextSaid m[0..scene.TEXT_BYTES]
          let n = int t.size
          if m.len != scene.TEXT_BYTES + n || int t.offset + n > int t.total || int t.total > got.len then panic "fieldclient: FAILED: a text's part is not what its record says\n"
          for i in 0..n { got[int t.offset + i] = m[scene.TEXT_BYTES + i] }
          if int t.offset + n < int t.total then act bytes scene.FieldDone { id = t.node, verb = scene.FieldRead, revision = t.serial, start = t.offset + t.size } "" else {
            told (int t.total)
            heard TEXT (int t.node) (int t.what) (int t.total)
          }
        }
      }
    }
  }
}

-- A record of what the program does to a field, into the ring.
fn act ring view byte, d std.scene.FieldDone, text str = if !std.scene.tryfield ring d text then panic "fieldclient: FAILED: a field's record into the ring\n"

-- The text the client was told whole, n bytes of got, is the script's
-- next.
fn told n int = {
  let was = "aaaa aaaa aaaa\n"
  let more = "aaaa aaaa aaaa\na"
  var same = false
  if texts == 0 then same = eq n "hi"
  if texts == 1 || texts == 2 then same = eq n "ab"
  if texts == 3 then same = eq n "paste!X"
  if texts == 4 then same = eq n was
  if texts == 5 then {
    same = n == big.len + more.len
    for i in 0..n {
      if same && got[i] != (if i < big.len then big[i] else more[i - big.len]) then same = false
    }
  }
  if texts == 6 then same = eq n "z"
  if !same then {
    print "fieldclient: FAILED: text " texts " of " n " bytes is not the script's\n"
    exit 1
  }
  texts = texts + 1
}

fn eq n int, s str -> bool = {
  if n != s.len then return false
  for i in 0..n { if got[i] != s[i] then return false }
  true
}

-- The client heard this: it is the script's next, and the last of them
-- ends the test.
fn heard what int, node int, a int, b int = {
  if seen >= wants.len || wants[seen].what != what || wants[seen].node != node || wants[seen].a != a || wants[seen].b != b && wants[seen].b != ANY then {
    print "fieldclient: FAILED: heard " what " of node " node " with " a " and " b " as number " seen
    if seen < wants.len then print ", where the script has " wants[seen].what " of node " wants[seen].node " with " wants[seen].a " and " wants[seen].b
    print "\n"
    exit 1
  }
  seen = seen + 1
  if seen == wants.len then {
    if texts != TOLD then {
      print "fieldclient: FAILED: " texts " texts were told\n"
      exit 1
    }
    print "fieldclient: " TYPED " characters typed into two fields were " SAIDS " messages, each where a field's text began or its rows grew; Tab, a paste's key and Command went on to the program; a submit emptied its field into a message, a copy and a cut said the selection, the program's text went in beside a later one, a press on the box left its field the keys, 5016 bytes came in two parts, and a submit asked for meanwhile came after them\n"
    exit 0
  }
}
