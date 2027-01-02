-- A G file's constants as controls, beside the file as text. Both change
-- one draft, sys.text_editor.document. A control replaces the bytes of
-- one checked number and nothing else. The compiler checks the draft
-- after each change, in a program of its own (sys.compiler.constants).
--
-- The caller opens the document with a session on the project that a
-- person let this program change. It runs drafts and brings updates.
-- Only its window changes the draft or what is kept about it here. The
-- checker leaves an answer, and the window takes it (take).
const ROWS int = 24

type Rows = buffer ROWS compiler.constants.Constant

-- What the compiler said of one text. Fault says why there are no rows.
type Checked = rec rows Rows, fault buffer 256 byte, more bool

-- The last check and the text it was of. Offsets hold for that text
-- alone, so once the draft is another it shows values and changes nothing.
global now Checked

global seen document.Kept
global any bool

-- What Restore puts back: the file as it was last read, or what the caller
-- brings (rebase).
global original document.Kept

global first Checked

-- The lines, by name. The original's constants keep theirs when they
-- are gone from the file, and nothing puts a definition back but its
-- author. The rest are the draft's.
global names buffer 48 buffer 64 byte

fn same a str, b str -> bool = std.ap.equal a b

-- Whether a press can step what is written here: a decimal number, with
-- or without a sign. Another notation, such as 0x20 or 007, or a comment
-- after the sign, is the author's to give up, like an expression.
fn plain text str -> bool = {
  let start = if text.len > 1 && text[0] == 45 then 1 else 0
  if text.len > start + 1 && text[start] == 48 then return false
  for b in text[start..text.len] { if b < 48 || b > 57 then return false }
  true
}

fn draft -> str = document.text[0..document.field.len]

-- Whether the draft is the text that was checked last. The texts are compared
-- once after a change of either, as in document.dirty.
global compared int = -1

global matches bool

fn checked -> bool = {
  if !any then return false
  if compared != document.stamp () then {
    matches = same (document.of (ref seen)) (draft ())
    compared = document.stamp ()
  }
  matches
}

fn current -> bool = checked () && now.fault.len == 0

fn find c ref Checked, name str -> int = {
  for i in 0..c.rows.len { if same c.rows[i].name name then return i }
  -1
}

-- ---- Checking ----

-- What a started check says, or that there is none.
fn collect started opt cell, answers rchan compiler.constants.Constant -> Checked = {
  var c = Checked { }
  if let child = started then {
    for row in answers {
      if row.name.len == 0 then c.fault = row.why else if c.rows.len < ROWS then push c.rows row else c.more = true
    }
    if let status = await child then if status == 0 then return c
  }
  failed "The compiler could not check this text."
}

fn failed why str -> Checked = {
  var c = Checked { }
  for b in why { push c.fault b }
  c
}

-- The text being checked, and its answer until the window takes it.
global asked document.Kept

global busy bool
global answer opt Checked

-- The compiler's check, sys.compiler.constants.main, comes from the caller
-- as a name or a prepared program.
fn checker program P, path buffer 255 byte, asks rchan bool, done wchan bool = {
  for _ in asks {
    let out, answers = channel compiler.constants.Constant 4
    let large = asked.len > compiler.constants.LIMIT
    let child = if let q = compiler.constants.request path (document.of (ref asked)) out then spawn prog program q else None
    answer = Some (if large then failed "This file is over 64 KiB, which is too long for controls." else collect child answers)
    if !send done true then return
  }
}

-- The file was read, so Restore puts back what it has now, once that is
-- checked. An answer on its way is about another text. A press that waits
-- was for a draft that is gone when the draft is the file's text.
global stale bool

fn reopen = {
  any = false
  stale = busy
  document.put (ref original) (document.of (ref document.saved))
  first = Checked { }
  if same (document.of (ref original)) (draft ()) then trim presses
}

-- Make a press that waited, then say whether the draft needs a check.
-- One runs at a time, and the draft can change meanwhile. The window's
-- loop calls this each time round, since an undo can bring back the
-- checked draft with no check to come. It then sends asks.
fn ask -> bool = {
  step ()
  if !document.loaded || busy || checked () then return false
  if any then document.put (ref asked) (draft ()) else document.put (ref asked) (document.of (ref original))
  busy = true
  true
}

-- The first text is the original, whatever was typed meanwhile.
fn take = {
  let c = try answer
  answer = None
  busy = false
  if stale then {
    stale = false
    return
  }
  now = c
  document.put (ref seen) (document.of (ref asked))
  compared = -1
  if !any then first = c
  any = true
  if c.fault.len == 0 then name ()
}

-- A text that does not parse has no rows, and the lines stay.
fn name = {
  trim names
  for row in first.rows { push names row.name }
  for row in now.rows { if find (ref first) row.name < 0 then push names row.name }
}

-- The draft is another text, which comes from another original. Both and
-- the original's check change together.
fn rebase text str, source str, checked Checked -> bool = {
  if !replace 0 document.field.len text then return false
  mark 0 0
  document.put (ref original) source
  first = checked
  trim presses
  std.ui.again ()
  true
}

-- ---- Changing the draft ----

-- Presses made before the last change is checked wait for the check, in
-- order, and apply to the value found then. Those on one control add up.
type Press = rec name buffer 64 byte, by int

global presses buffer 48 Press

-- One change makes the next press wait for another check. An error in
-- the draft ends them all.
fn step = {
  if checked () && now.fault.len > 0 then trim presses
  while presses.len > 0 && checked () {
    let next = presses[0]
    var rest = buffer 48 Press
    for p in presses[1..presses.len] { push rest p }
    presses = rest
    apply next
  }
}

fn apply p Press = {
  use compiler.constants
  let n = p.by
  let i = find (ref now) p.name
  if i < 0 then return
  let c = now.rows[i]
  if c.form != constants.Literal || !plain seen.bytes[c.first..c.end] then return
  let limit = if c.kind == constants.U32 then 4294967295 else 9223372036854775807
  let least = if c.kind == constants.U32 then 0 else -limit - 1
  if n > 0 && c.value > limit - n || n < 0 && c.value < least - n then return
  var text = buffer 20 byte
  decimal (ref text) (c.value + n)
  let _ = replace c.first c.end text
}

fn press name buffer 64 byte, n int = {
  var known = false
  for i in 0..presses.len {
    if same presses[i].name name then {
      presses[i].by = presses[i].by + n
      known = true
    }
  }
  if !known then push presses Press { name, n }
  step ()
}

-- How long the draft was when it had no room for a change.
global full int

-- The field's own edit, so undo takes it back. The new bytes stay
-- selected, which shows the place in the source. False, with the draft as
-- it was, when the text would be too long.
fn replace start int, end int, text str -> bool = {
  if document.field.len - (end - start) + text.len > document.LIMIT then {
    full = document.field.len
    std.ui.again ()
    return false
  }
  mark start end
  document.room (document.field.len + text.len)
  if !std.ui.paste (ref document.field) document.text text then return false
  mark start (start + text.len)
  true
}

fn mark start int, end int = {
  document.field.anchor = start
  document.field.caret = end
  std.ui.again ()
}

fn decimal out ref buffer 20 byte, value int = {
  var digits = arr 20 byte
  var start = digits.len
  var left = value
  loop {
    let digit = left % 10
    start = start - 1
    digits[start] = byte (48 + (if digit < 0 then -digit else digit))
    left = left / 10
    if left == 0 then break
  }
  if value < 0 then push out 45
  for b in digits[start..digits.len] { push out b }
}

-- ---- The window's part ----

global source bool
global show bool

-- The constant whose expression a person may be about to give up.
global giving buffer 64 byte

-- A line keeps its key while others come and go before it, so a press that
-- began on one constant cannot end on the next.
fn key name str -> int = {
  var h = u64 2166136261
  for b in name { h = (h ^ u64 b) * 16777619 & 0xFFFFFFFF }
  int h
}

fn controls = {
  use std.ui
  ui.box { w = ui.FILL, maxh = ui.winh / 2, scroll = true, gap = 16 } {
    for i in 0..names.len {
      ui.key (key names[i])
      ui.box { w = ui.FILL, gap = 6 } { control names[i] }
    }
  }
  for row in now.rows {
    if row.form == compiler.constants.Refused then {
      ui.text "Only this file was checked. What it uses from elsewhere may be fine there." DIM
      break
    }
  }
  if now.fault.len > 0 then ui.para now.fault INK
  if now.more then ui.text "This file has more constants than fit here." DIM
  if full > 0 && full == document.field.len then ui.text "4 MiB limit reached" DIM
}

-- A check takes a few milliseconds. The line stays as the last one left
-- it, so it does not blink with every key. A press changes the draft only
-- while the check is of the draft.
fn control name buffer 64 byte = {
  use std.ui compiler.constants
  let i = find (ref now) name
  if i < 0 then {
    ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      ui.box { w = 150 } { ui.cut name DIM ui.Start }
      if now.fault.len == 0 && !now.more then ui.text "No longer in this file" DIM
    }
    return
  }
  let c = now.rows[i]
  let number = c.form == constants.Literal && plain seen.bytes[c.first..c.end]
  let other = c.form != constants.Refused && !number
  ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
    ui.box { w = 150 } { ui.cut name INK ui.Start }
    if number && button 1 "-" false then press name (-1)
    var value = buffer 20 byte
    if c.form != constants.Refused then decimal (ref value) c.value
    ui.box { w = 60, across = ui.Center } { ui.text value INK }
    if number && button 2 "+" false then press name 1
    if other && button 3 "Replace..." false then {
      giving = name
      ui.again ()
    }
    ui.box { w = ui.FILL } { }
    restore c
    if button 5 "View Source" false && current () then {
      source = true
      show = true
      mark c.start c.end
    }
  }
  if c.form == constants.Refused then ui.para c.why DIM
  if other then {
    ui.box { row = true, gap = 6 } {
      ui.text "Written as" DIM
      ui.text seen.bytes[c.first..c.end] INK
    }
    if same giving name then give c
  }
}

-- A number in place of an expression is the author's choice alone.
fn give c compiler.constants.Constant = {
  use std.ui
  var value = buffer 20 byte
  decimal (ref value) c.value
  ui.box { row = true, gap = 8, across = ui.Center } {
    ui.text "Replace this with the number" INK
    ui.text value INK
    if button 6 "Replace" false && current () then {
      trim giving
      let _ = replace c.first c.end value
    }
    if button 7 "Keep" false then {
      trim giving
      ui.again ()
    }
  }
}

fn restore c compiler.constants.Constant = {
  let i = find (ref first) c.name
  if i < 0 then return
  let old = first.rows[i]
  let text = original.bytes[old.first..old.end]
  if same text seen.bytes[c.first..c.end] then return
  if button 4 "Restore" false && current () then { let _ = replace c.first c.end text }
}

-- The definition is selected when the text appears, and has the keys.
fn code = {
  if !source then return
  if show then {
    std.ui.grab ()
    show = false
  }
  edit ()
}
