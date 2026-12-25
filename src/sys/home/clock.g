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

-- Which file this desktop uses. Before the first save there is none. A
-- request without a file is a creation whose receipt has yet to be read.
type Choice = rec file std.fs.FileRef, request std.fs.RequestId

persist choice Choice

-- What the desktop shows: the last valid offset read or saved, else UTC.
global offset int

-- The bytes behind it and the revision a save must replace.
global text buffer LIMIT byte

global revision std.fs.Token

-- Counts the texts read or saved. A draft keeps the one it was made
-- from, so it can never be saved over a text the person has not seen.
global edition int

global base int

-- Why the current file cannot be used. The offset above stays.
global problem Problem

global line int
global status std.fs.Status

-- A change waits here until its save succeeds. The worker saves `wanted`
-- so another press during a save cannot be mistaken for the saved one.
global draft opt int

global failure std.fs.Status
global wanted int
global busy bool

type Ask = enum#u32 Read#0 | Save#1 | Replace#2 | Changed#3

global asks opt wchan Ask

-- True answers the page. False says the file changed by another hand.
global answers opt rchan bool

-- What the desktop needs to open the document in another program.
type Volume = rec tx opt wchan std.fs.Attach

global volume Volume

fn available -> bool = if asks then true else false

fn ask what Ask = {
  if busy then return
  select {
    send asks what ok => busy = ok
    default => { }
  }
  std.ui.again ()
}

fn save = {
  base = edition
  submit Save
}

fn submit what Ask = {
  if busy then return
  if let value = draft then {
    wanted = value
    ask what
  }
}

fn change minutes int = {
  let now = if let value = draft then value else offset
  choose_offset (look.max FIRST (look.min LAST (now + minutes)))
}

fn utc = choose_offset 0

fn choose_offset minutes int = {
  if draft then { } else base = edition
  draft = Some minutes
  failure = std.fs.Ok
  submit Save
  std.ui.again ()
}

-- The file is out of reach. Give what the clock shows a new one.
fn recreate = {
  if busy then return
  choice = Choice { }
  trim text
  problem = Fine
  status = std.fs.Ok
  replace ()
}

-- Write a whole new document over whatever this one says now.
fn replace = {
  if busy then return
  if draft then { } else draft = Some offset
  base = edition
  submit Replace
}

fn discard = {
  draft = None
  failure = std.fs.Ok
  std.ui.again ()
}

-- Open the document in the text editor. The page follows its saves.
fn edit window int = {
  if let root = lend (ref volume) then launch.edit window root choice.file "Clock"
}

fn lend held ref Volume -> opt std.fs.Root = {
  if let tx = held.tx then {
    held.tx = Some (clone tx)
    return Some std.fs.Root { tx }
  }
  None
}

-- A press made during the save goes out next. A failed save waits for
-- the person.
fn answered message opt bool = {
  if message then {
    if !message then return std.ui.again ()
    busy = false
    if failure == std.fs.Ok then submit Save
  } else {
    busy = false
    asks = None
    answers = None
    status = std.fs.Offline
  }
  std.ui.again ()
}

-- The task opens a session for each operation and gives it back. The
-- open drawings can hold all but one of the service's sessions. Settle a
-- creation of unknown outcome before saving again, or it makes two files.
-- A rename changes the revision too. When the text is still the one the
-- draft was made from there is nothing to ask, so save over it again.
fn follow given std.fs.Root, requests rchan Ask, reply wchan bool = {
  var root = given
  var what = Read
  var reread = false
  loop {
    if what == Read || what == Changed && status == std.fs.Ok || reread || unsettled () then read (ref root)
    if what == Save || what == Replace then {
      let known = base == edition && (problem == Fine || what == Replace)
      failure = if status != std.fs.Ok then status else if known then write (ref root) else std.fs.Conflict
      if failure == std.fs.Conflict && known && !reread then {
        reread = true
        continue
      }
    }
    reread = false
    if !send reply (what != Changed) then return
    -- Sleep until the page asks or the file changes. Dropping the wait
    -- gives its session back before the next operation opens one.
    let woke, wakes = channel std.fs.Status 1
    let task = if let found = seen then Some (spawn coro watch std.fs.Root { clone root.tx } choice.file found (clone woke)) else None
    what = select {
      recv requests next => if let asked = next then asked else return
      recv wakes why => {
        let reason = try why
        seen = None
        status = if reason == std.fs.Missing then std.fs.Ok else reason
        Changed
      }
    }
    drop task
  }
}

fn watch given std.fs.Root, target std.fs.FileRef, known std.fs.Token, woke wchan std.fs.Status = {
  var root = given
  let status, access = connect (ref root) std.fs.ReadOnly target.file
  let _ = send woke (if let session = access then {
    var s = session
    std.fs.wait (ref s) target known
  } else status)
}

-- The session this task just dropped can be the last one the service has.
-- It is free again on the service's next turn, so ask a few times.
fn connect root ref std.fs.Root, access std.fs.Access, file int -> std.fs.Status, opt std.fs.Session = {
  for _ in 0..8 {
    let status, session = std.fs.connect root access (arr 32 byte) file
    if status != std.fs.Full then return status, session
  }
  return std.fs.Full, None
}

fn unsettled -> bool = choice.file.file == 0 && choice.request.client != 0

-- The revision to wait against, usable or not. Waiting against an older
-- one returns at once, so a file that cannot be found has none.
global seen opt std.fs.Token

fn read root ref std.fs.Root = {
  use std.fs
  seen = None
  let connected, access = connect root fs.Ordinary 1
  status = connected
  if let session = access then {
    var s = session
    if unsettled () then {
      let made = fs.recover (ref s) choice.request
      if made.status == fs.Ok then choose made.info else if made.status == fs.Missing then choice = Choice { } else {
        status = made.status
        return
      }
      commit choice
    }
    if choice.file.file == 0 then return
    let file = fs.lookup (ref s) choice.file.file
    status = file.status
    if status != fs.Ok then return
    seen = Some file.info.revision
    var fresh = buffer LIMIT byte
    let loaded = body (ref s) file (ref fresh)
    let _ = fs.close (ref s) file.file 0 { }
    if loaded == fs.Ok then return accept fresh file.info.revision
    if loaded != fs.Invalid && loaded != fs.Conflict then status = loaded else {
      trim text
      edition = edition + 1
      revision = file.info.revision
      problem = if loaded == fs.Conflict then Both else Text
    }
  }
}

fn choose info std.fs.FileInfo = {
  choice = Choice { file = std.fs.FileRef { info.filesystem, info.file } }
}

-- Two unmerged versions of the file are a conflict to resolve in the
-- file, never a silent pick.
fn body s ref std.fs.Session, file std.fs.Result, out ref buffer LIMIT byte -> std.fs.Status = {
  use std.fs
  if file.info.file != choice.file.file || !std.ap.equal file.info.filesystem choice.file.filesystem then return fs.CrossFilesystem
  if !fs.hasblob file.info then return fs.Invalid
  let second, _ = fs.head s file.file 1
  if second != fs.End then return if second == fs.Ok then fs.Conflict else second
  let size = load int file.info.descriptor 8
  if size < 0 || size > LIMIT then return fs.Invalid
  var bytes = arr fs.CHUNK byte
  while out.len < size {
    let got, n = fs.read s file.file out.len bytes
    if got != fs.Ok then return got
    if n <= 0 || n > size - out.len then return fs.Damaged
    for c in bytes[0..n] { push out c }
  }
  fs.Ok
}

fn accept fresh str, at_revision std.fs.Token = {
  let p = parse fresh
  if !std.ap.equal text fresh then edition = edition + 1
  trim text
  for c in fresh { push text c }
  revision = at_revision
  problem = p.problem
  line = p.line
  if problem == Fine then offset = p.offset
}

-- A reply lost after publication leaves its receipt. Read that before
-- telling the person the change was not saved.
fn write root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  let value = wanted
  let fresh = compose text value
  if fresh.len == 0 then return fs.Full
  var result = fs.Result { }
  for attempt in 0..2 {
    let connected, access = connect root fs.Ordinary 1
    if let session = access then {
      var s = session
      result = if attempt == 0 then publish (ref s) fresh id else fs.recover (ref s) id
    } else return connected
    if attempt == 1 && result.status == fs.Missing then return fs.Offline
    if result.status != fs.Offline then break
  }
  if result.status == fs.Missing then status = fs.Missing
  if result.status != fs.Ok then return result.status
  if choice.file.file != result.info.file then {
    choose result.info
    commit choice
  }
  status = fs.Ok
  seen = Some result.info.revision
  accept fresh result.info.revision
  base = edition
  if let latest = draft then { if latest == value then draft = None }
  fs.Ok
}

fn publish s ref std.fs.Session, fresh str, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  let w = if choice.file.file != 0 then fs.replace s choice.file revision else create s id
  if w.status != fs.Ok then return w
  var done = 0
  while done < fresh.len {
    let put, n = fs.write s w.file done fresh[done..fresh.len]
    if put != fs.Ok || n <= 0 then {
      let _ = fs.close s w.file fs.DISCARD ({ })
      return fs.Result { status = (if put == fs.Ok then fs.Damaged else put) }
    }
    done = done + n
  }
  fs.close s w.file fs.SYNC id
}

-- The name is only a place to put a new file. Keep the request first so
-- a restart can find the file it made. An existing Clock is someone's.
fn create s ref std.fs.Session, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  choice = Choice { request = id }
  commit choice
  var made = fs.Result { status = fs.Occupied }
  for n in 1..10 {
    let name = if n == 1 then look.words "Settings/Clock" else look.num "Settings/Clock " n
    made = fs.open s name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if made.status != fs.Occupied then break
  }
  made
}
