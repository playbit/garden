-- A G file's constants as controls, beside the file as text. Both change
-- one draft, sys.text_editor.document. A control replaces the bytes of
-- one checked number and nothing else. The compiler checks the draft
-- after each change, in a program of its own (sys.compiler.constants).
--
-- The caller opens the document with a session on the project that a
-- person let this program change. It runs drafts and brings updates.
const ROWS int = 24

type Rows = buffer ROWS compiler.constants.Constant

-- What the compiler said of one text. Fault says why there are no rows.
type Checked = rec rows Rows, fault buffer 256 byte, more bool

-- The last check and the text it was of. Offsets hold for that text
-- alone, so once the draft is another it shows values and changes nothing.
global now Checked

global seen buffer document.LIMIT byte
global any bool
global busy bool

-- The file as the project's source has it, which Restore puts back.
global original buffer document.LIMIT byte

global first Checked

-- The names that have had a control. One that is gone from the file keeps
-- its line, and nothing puts the definition back but its author.
global names buffer ROWS buffer 64 byte

fn same a str, b str -> bool = std.ap.equal a b

-- Whether a press can step what is written here: decimal digits, with or
-- without a sign. Another notation, or a comment after the sign, is the
-- author's to give up, like an expression.
fn plain text str -> bool = {
  let start = if text.len > 1 && text[0] == 45 then 1 else 0
  for b in text[start..text.len] { if b < 48 || b > 57 then return false }
  true
}

fn draft -> str = document.text[0..document.field.len]
fn current -> bool = any && !busy && same seen (draft ()) && now.fault.len == 0

fn find c ref Checked, name str -> int = {
  for i in 0..c.rows.len { if same c.rows[i].name name then return i }
  -1
}

-- ---- Checking ----

fn check path str, source str -> Checked = {
  var c = Checked { }
  let out, answers = channel compiler.constants.Constant 4
  if let child = compiler.constants.start path source out then {
    for row in answers {
      if row.name.len == 0 then c.fault = row.why else if c.rows.len < ROWS then push c.rows row else c.more = true
    }
    if let status = await child then if status == 0 then return c
  }
  trim c.rows
  trim c.fault
  for b in "The compiler could not check this text." { push c.fault b }
  c
}

-- A name keeps its line after its definition is gone, until a new one
-- needs the room. There are no more rows than lines, so one is free.
fn keep name buffer 64 byte = {
  for known in names { if same known name then return }
  if names.len < ROWS then {
    push names name
    return
  }
  for i in 0..names.len {
    if find (ref now) names[i] < 0 then {
      names[i] = name
      return
    }
  }
}

-- One check at a time. The draft can change while it runs.
fn checker path buffer 255 byte, asks rchan bool, done wchan bool = {
  for _ in asks {
    var text = buffer document.LIMIT byte
    for b in draft () { push text b }
    let c = check path text
    if !any then for b in text { push original b }
    if !any then first = c
    now = c
    trim seen
    for b in text { push seen b }
    any = true
    busy = false
    for row in c.rows { keep row.name }
    step ()
    if !send done true then return
  }
}

fn stale -> bool = document.loaded && !busy && !(any && same seen (draft ()))

-- The project's source is another text from now on.
fn rebase path str, text str = {
  trim original
  for b in text { push original b }
  first = check path text
}

-- ---- Changing the draft ----

-- A press on a control before the last change is checked waits for the
-- check, and applies to the value found then.
global waiting buffer 64 byte

global by int

fn step = {
  use compiler.constants
  if by == 0 || !current () then return
  let i = find (ref now) waiting
  let n = by
  by = 0
  if i < 0 then return
  let c = now.rows[i]
  if c.form != constants.Literal || !plain seen[c.first..c.end] then return
  let limit = if c.kind == constants.U32 then 4294967295 else 9223372036854775807
  let least = if c.kind == constants.U32 then 0 else -limit - 1
  if n > 0 && c.value > limit - n || n < 0 && c.value < least - n then return
  var text = buffer 20 byte
  decimal (ref text) (c.value + n)
  let _ = replace c.first c.end text
}

fn press name buffer 64 byte, n int = {
  if by != 0 && !same waiting name then return
  waiting = name
  by = by + n
  step ()
}

-- The field's own edit, so undo takes it back. The new bytes stay
-- selected, which shows the place in the source.
-- False, and the draft as it was, when the text would be too long.
fn replace start int, end int, text str -> bool = {
  if document.field.len - (end - start) + text.len > document.LIMIT then return false
  mark start end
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

fn controls = {
  use std.ui
  ui.box { w = ui.FILL, gap = 16 } {
    for i in 0..names.len {
      ui.key (1000 + i)
      ui.box { w = ui.FILL, gap = 6 } { control names[i] }
    }
    if now.fault.len > 0 then ui.para now.fault INK
    if now.more then ui.text "This file has more constants than fit here." DIM
  }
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
      if now.fault.len == 0 then ui.text "No longer in this file" DIM
    }
    return
  }
  let c = now.rows[i]
  let number = c.form == constants.Literal && plain seen[c.first..c.end]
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
      ui.text seen[c.first..c.end] INK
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
  let text = original[old.first..old.end]
  if same text seen[c.first..c.end] then return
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
