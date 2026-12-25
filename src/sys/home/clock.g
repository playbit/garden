-- The clock this desktop shows reads its display offset from an ordinary
-- text file. The desktop remembers which file by identity, so a rename
-- keeps the choice and another desktop can choose another file.
--
--     # Los Angeles in winter
--     offset_minutes = -480
--
-- Blank lines and lines starting with # are the person's own. Anything
-- else refuses the whole document (docs/home.md, "The Clock document").
const LIMIT int = 4096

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
fn compose old str, value int -> buffer LIMIT byte = {
  var out = buffer LIMIT byte
  let p = parse old
  let digits = look.num "" value
  if p.problem == Fine then {
    if old.len - (p.end - p.start) + digits.len > LIMIT then return out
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

-- What the document's cell last found. A draft keeps the edition it was
-- made from, so it can never be saved over a text the page has not shown.
-- News answers no request. The file changed by another hand.
type State = rec
  offset int,
  edition int,
  file std.fs.FileRef,
  status std.fs.Status,
  problem Problem,
  line int,
  failure std.fs.Status,
  unsettled bool,
  news bool

global now State

-- A change waits here until its save succeeds. `sent` is the one on its
-- way, so another press meanwhile cannot be mistaken for the saved one.
global draft opt int

global sent opt int
global base int
global failure std.fs.Status
global busy bool

type Kind = enum#u32 Read#0 | Save#1 | Replace#2 | Create#3
type Ask = rec what Kind, value int, base int

global asks opt wchan Ask
global answers opt rchan State
global child opt cell

-- What the desktop needs to open the document in another program.
type Volume = rec tx opt wchan std.fs.Attach

global volume Volume

-- What the document's cell starts with. The first read is already asked
-- for. When that cell cannot start or ends, its answers close.
--
-- A filesystem call takes more coroutine stacks than Home has to spare
-- beside its open drawings, so the caller gives the document a cell.
fn begin root std.fs.Root -> document.Start = {
  let ask, requests = channel Ask 1
  let reply, states = channel State 1
  asks = Some ask
  answers = Some states
  busy = false
  reread ()
  document.Start { root, requests, reply }
}

fn available -> bool = if asks then true else false

fn ask what Kind, value int = {
  select {
    send asks Ask { what, value, base } ok => busy = ok
    default => { }
  }
  std.ui.again ()
}

fn reread = { if !busy then ask Read 0 }

fn submit what Kind = {
  if busy then return
  if let value = draft then {
    sent = Some value
    ask what value
  }
}

fn save = {
  if busy then return
  base = now.edition
  submit Save
}

-- Write a whole new document over whatever this one says now.
fn replace = {
  if busy then return
  if draft then { } else draft = Some now.offset
  base = now.edition
  submit Replace
}

-- The file is out of reach. Give what the clock shows a new one.
fn recreate = {
  if busy then return
  if draft then { } else draft = Some now.offset
  submit Create
}

fn change minutes int = {
  let shown = if let value = draft then value else now.offset
  choose_offset (look.max FIRST (look.min LAST (shown + minutes)))
}

fn utc = choose_offset 0

fn choose_offset minutes int = {
  if draft then { } else base = now.edition
  draft = Some minutes
  failure = std.fs.Ok
  submit Save
  std.ui.again ()
}

fn discard = {
  draft = None
  failure = std.fs.Ok
  std.ui.again ()
}

-- Open the document in the text editor. The page follows its saves.
fn edit window int = {
  if let root = lend (ref volume) then launch.edit window root now.file "Clock"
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
fn answered message opt State = {
  if let state = message then {
    now = state
    if state.news then return std.ui.again ()
    busy = false
    if let value = sent then {
      failure = state.failure
      if failure == std.fs.Ok then {
        base = state.edition
        if let latest = draft then { if latest == value then draft = None }
      }
    }
    sent = None
    if failure == std.fs.Ok then submit Save
  } else {
    busy = false
    asks = None
    answers = None
    child = None
  }
  std.ui.again ()
}
