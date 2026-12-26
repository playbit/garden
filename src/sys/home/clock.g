-- The clock this desktop shows reads its display offset from an ordinary
-- text file. The desktop remembers which file by identity, so a rename
-- keeps the choice and another desktop can choose another file.
--
--     # Los Angeles in winter
--     offset_minutes = -480
--
-- Blank lines and lines starting with # are the person's own. Anything
-- else refuses the whole document (docs/home.md, "The Clock document").
const FIRST int = -720

const LAST int = 840
const KEY str = "offset_minutes"

type Problem = enum#u32 Fine#0 | Unknown#1 | Number#2 | Range#3 | Repeated#4 | Absent#5 | Text#6 | Both#7

-- The value's place in the text lets a save keep every other byte.
type Parsed = rec
  problem Problem,
  line int,
  offset int,
  start int,
  end int

fn space c byte -> bool = c == 32 || c == 9

fn parse text str -> Parsed = {
  var found = Parsed { problem = Absent }
  var line = 0
  var next = 0
  while next < text.len {
    line = line + 1
    var a = next
    var b = next
    while b < text.len && text[b] != 10 { b = b + 1 }
    next = b + 1
    while a < b && space text[a] { a = a + 1 }
    while b > a && space text[b - 1] { b = b - 1 }
    if a == b || text[a] == 35 then continue
    if b - a <= KEY.len || !data.same text[a..a + KEY.len] KEY then return Parsed { problem = Unknown, line = line }
    a = a + KEY.len
    while a < b && space text[a] { a = a + 1 }
    if a == b || text[a] != 61 then return Parsed { problem = Unknown, line = line }
    if found.problem == Fine then return Parsed { problem = Repeated, line = line }
    a = a + 1
    while a < b && space text[a] { a = a + 1 }
    found = number text a b
    found.line = line
    if found.problem != Fine then return found
  }
  found
}

-- Clamp while reading, so no length of number can overflow.
fn number text str, start int, end int -> Parsed = {
  var i = start
  let negative = i < end && text[i] == 45
  if i < end && (negative || text[i] == 43) then i = i + 1
  if i == end then return Parsed { problem = Number }
  var n = 0
  while i < end {
    if text[i] < 48 || text[i] > 57 then return Parsed { problem = Number }
    n = look.min (LAST + 1) (n * 10 + int text[i] - 48)
    i = i + 1
  }
  if negative then n = -n
  if n < FIRST || n > LAST then return Parsed { problem = Range }
  Parsed { problem = Fine, offset = n, start = start, end = end }
}

-- Replace just the number in a document that has one. Otherwise write a
-- whole new document, which only an explicit choice may do. Nothing comes
-- back when the longer number no longer fits beside the person's notes.
fn compose old str, value int -> buffer document.LIMIT byte = {
  var out = buffer document.LIMIT byte
  let p = parse old
  let digits = look.num "" value
  if p.problem == Fine then {
    if old.len - (p.end - p.start) + digits.len > document.LIMIT then return out
    for c in old[0..p.start] { push out c }
    for c in digits { push out c }
    for c in old[p.end..old.len] { push out c }
    return out
  }
  for c in KEY { push out c }
  for c in " = " { push out c }
  for c in digits { push out c }
  push out 10
  out
}

-- What the desktop shows: the last valid offset read or saved, else UTC.
global offset int

-- Why the current document cannot be used. The offset above stays.
global problem Problem

global line int
global link document.Link

-- What the desktop needs to open the document in another program.
type Volume = rec tx opt wchan std.fs.Attach

global volume Volume

-- A change waits here until its save succeeds. `sent` is the one on its
-- way, so another press meanwhile cannot be mistaken for the saved one.
global draft opt int

global sent int

fn change minutes int = {
  let shown = if let value = draft then value else offset
  choose_offset (look.max FIRST (look.min LAST (shown + minutes)))
}

fn utc = choose_offset 0

fn choose_offset minutes int = {
  if draft then { } else link.base = link.now.edition
  draft = Some minutes
  link.failure = std.fs.Ok
  submit ()
  std.ui.again ()
}

-- A malformed document is only rewritten by an explicit replacement.
fn submit = {
  if problem == Fine then return publish document.Save
  if draft then { if !link.busy then link.failure = std.fs.Conflict }
}

fn save = {
  if link.busy then return
  link.base = link.now.edition
  submit ()
}

-- Write a whole new document over whatever this one says now.
fn replace = renew document.Save

-- The file is out of reach. Give what the clock shows a new one.
fn recreate = renew document.Create

fn renew what document.Kind = {
  if link.busy then return
  if draft then { } else draft = Some offset
  link.base = link.now.edition
  publish what
}

fn publish what document.Kind = {
  if link.busy then return
  if let value = draft then {
    let text = compose (if what == document.Create then "" else link.now.text) value
    sent = value
    std.ui.again ()
    if text.len == 0 then link.failure = std.fs.Full else document.save (ref link) what "Settings/Clock" text
  }
}

fn discard = {
  draft = None
  link.failure = std.fs.Ok
  std.ui.again ()
}

-- Open the document in the text editor. The page follows its saves.
fn edit window int = {
  if let root = lend (ref volume) then launch.edit window root link.now.file "Clock"
}

fn lend held ref Volume -> opt std.fs.Root = {
  if let tx = held.tx then {
    held.tx = Some (clone tx)
    return Some std.fs.Root { tx }
  }
  None
}

-- A press made during a save goes out next, from the text just saved. A
-- failed save waits for the person.
fn answered message opt document.State = {
  let saved = document.answered (ref link) message
  adopt ()
  if link.failure == std.fs.Ok then {
    if let latest = draft then { if saved && latest == sent then draft = None }
    submit ()
  }
}

fn adopt = {
  let now = ref link.now
  problem = Fine
  if now.file.file == 0 || now.status != std.fs.Ok then return
  if now.readable != std.fs.Ok then {
    problem = if now.readable == std.fs.Conflict then Both else Text
    return
  }
  let p = parse now.text
  problem = p.problem
  line = p.line
  if p.problem == Fine then offset = p.offset
}
