-- One setting's text file, kept for a desktop by a small program in a
-- cell of its own. The program remembers which file it is and talks to
-- the filesystem. What the text means is up to the page that reads it.
--
-- A filesystem call takes more coroutine stacks than Home has to spare
-- beside its open drawings.
const LIMIT int = 2048

type Kind = enum#u32 Read#0 | Save#1 | Create#2 | Open#3

-- A save replaces the whole text of the edition it was made from. A
-- document without a file is created at name, or at the next free one.
-- Open changes to another file.
type Ask = rec
  what Kind,
  base int,
  file std.fs.FileRef,
  name buffer 64 byte,
  text buffer LIMIT byte

-- What else is in the folder the program was given, to choose from.
const SHELF int = 16

type Entry = rec file int, name buffer 48 byte

-- What the program last found. The edition counts the texts it has read
-- or saved. A file that cannot be used as text is readable when repaired:
-- Invalid is no short text and Conflict two versions of it. News answers
-- no request. Another hand changed the file.
type State = rec
  text buffer LIMIT byte,
  edition int,
  file std.fs.FileRef,
  status std.fs.Status,
  readable std.fs.Status,
  failure std.fs.Status,
  unsettled bool,
  news bool,
  filesystem arr 16 byte,
  shelf buffer SHELF Entry,
  more bool

-- ---- The page's end ----

-- The base is the edition a draft was made from, so a draft can never be
-- saved over a text the page has not shown. Others counts the texts that
-- came from elsewhere.
type Link = rec
  now State,
  base int,
  others int,
  failure std.fs.Status,
  busy bool,
  saving bool,
  asks opt wchan Ask,
  answers opt rchan State,
  child opt cell

-- What the program starts with. The first read is already asked for. When
-- that cell cannot start or ends, its answers close.
fn begin l ref Link, root std.fs.Root, folder str -> Start = {
  let ask, requests = channel Ask 1
  let reply, states = channel State 1
  l.asks = Some ask
  l.answers = Some states
  l.busy = false
  reread l
  Start { root, requests, reply, look.words folder }
}

fn available l ref Link -> bool = if l.asks then true else false
fn reread l ref Link = submit l { base = l.base }
fn open l ref Link, file int = submit l { what = Open, base = l.base, file = std.fs.FileRef { l.now.filesystem, file } }

fn save l ref Link, what Kind, name str, text str = {
  var q = Ask { what = what, base = l.base }
  for c in name { push q.name c }
  for c in text { push q.text c }
  submit l q
}

fn submit l ref Link, q Ask = {
  if l.busy then return
  let saving = q.what == Save || q.what == Create
  select {
    send l.asks q ok => {
      l.busy = ok
      l.saving = ok && saving
    }
    default => { }
  }
  std.ui.again ()
}

-- Whether the message answers a save, whose result is then l.failure.
fn answered l ref Link, message opt State -> bool = {
  std.ui.again ()
  if let state = message then {
    if state.edition != l.now.edition && (state.news || !l.saving || state.failure != std.fs.Ok) then l.others = l.others + 1
    if state.news then {
      l.now = state
      return false
    }
  }
  let saving = l.saving
  l.busy = false
  l.saving = false
  if let state = message then {
    l.now = state
    if saving then {
      l.failure = state.failure
      if l.failure == std.fs.Ok then l.base = state.edition
    }
    return saving
  }
  l.asks = None
  l.answers = None
  l.child = None
  false
}

-- Once a person has been told of a newer text, or there is no document to
-- save over, a draft goes on from what is shown. Any other failure leaves
-- the base, so a text that changed since is still a conflict.
fn rebase l ref Link = {
  if l.failure == std.fs.Conflict || l.now.file.file == 0 then l.base = l.now.edition
}

-- What the desktop needs to open a document in another program.
type Volume = rec tx opt wchan std.fs.Attach

global volume Volume

-- Open the document in the text editor. The page follows its saves.
fn edit l ref Link, window int, title str = {
  if let root = lend (ref volume) then launch.edit window root l.now.file title
}

fn lend held ref Volume -> opt std.fs.Root = {
  if let tx = held.tx then {
    held.tx = Some (clone tx)
    return Some std.fs.Root { tx }
  }
  None
}

-- ---- The program ----

-- The folder is listed with every read. It can be empty.
type Start = rec
  root std.fs.Root,
  asks rchan Ask,
  answers wchan State,
  folder buffer 64 byte

-- Which file this desktop uses. Before the first save there is none. A
-- request without a file is a creation whose receipt has yet to be read.
type Choice = rec file std.fs.FileRef, request std.fs.RequestId

persist choice Choice

global now State

-- The revision a save must replace.
global revision std.fs.Token

-- The revision to wait against, usable or not. Waiting against an older
-- one returns at once, so a file that cannot be found has none. Neither
-- has one that became an alias, whose target this cannot wait for.
global seen opt std.fs.Token

-- When a wait or a read fails, the file is read again after this long.
-- There can be nothing to wait for: the bytes of a revision from another
-- device can arrive after it, and that is no change. A file that is gone
-- is only looked for on request.
const REST Duration = 2sec

-- Between requests this waits for another hand to change the file.
-- Dropping the wait gives its session back for the next operation.
-- Without a free session the file was not looked at, so there is no news
-- and the last reading stands, with the revision to wait against.
fn main start Start = {
  use std.fs
  var root = fs.Root { clone start.root.tx }
  var resting = false
  loop {
    let woke, wakes = channel fs.Status 1
    let task = if resting then Some (spawn coro rest (clone woke)) else if let known = seen then Some (spawn coro watch fs.Root { clone root.tx } choice.file known (clone woke)) else None
    var why = fs.Ok
    let asked = select {
      recv start.asks next => if let q = next then Some q else return
      recv wakes reason => {
        why = try reason
        None
      }
    }
    drop task
    resting = why != fs.Ok && why != fs.Missing
    if resting then continue
    let known = now.status
    let against = seen
    now.news = if asked then false else true
    if let q = asked then perform (ref root) q start.folder else read (ref root) start.folder
    resting = now.status != fs.Ok && now.status != fs.Missing
    if now.news && now.status == fs.Full then {
      now.status = known
      seen = against
      continue
    }
    now.file = choice.file
    now.unsettled = unsettled ()
    if !send start.answers now then return
  }
}

fn rest woke wchan std.fs.Status = {
  std.time.sleep REST
  let _ = send woke std.fs.Ok
}

fn watch given std.fs.Root, target std.fs.FileRef, known std.fs.Token, woke wchan std.fs.Status = {
  var root = given
  let status, access = connect (ref root) std.fs.ReadOnly target.file
  let _ = send woke (if let session = access then {
    var s = session
    std.fs.wait (ref s) target known
  } else status)
}

-- The session this program just dropped can be the last one the service
-- has. It is free again on the service's next turn, so ask a few times.
fn connect root ref std.fs.Root, access std.fs.Access, file int -> std.fs.Status, opt std.fs.Session = {
  for _ in 0..8 {
    let status, session = std.fs.connect root access (arr 32 byte) file
    if status != std.fs.Full then return status, session
  }
  return std.fs.Full, None
}

fn unsettled -> bool = choice.file.file == 0 && choice.request.client != 0

-- Each request opens a session and gives it back. The open drawings can
-- hold most of the service's ten. Settle a creation of unknown
-- outcome before saving again, or it makes two files. A rename changes
-- the revision too. When the text is still the one the draft was made
-- from there is nothing to ask the person, so save over it once more.
-- When the document cannot be made, a later save starts from its text.
fn perform root ref std.fs.Root, q Ask, folder str = {
  use std.fs
  if q.what == Create || q.what == Open then {
    choice = Choice { file = q.file }
    if q.what == Open then commit choice
    trim now.text
    for c in q.text { push now.text c }
    now.edition = now.edition + 1
    now.readable = fs.Ok
    now.status = fs.Ok
  }
  let looking = q.what == Read || q.what == Open
  var reread = looking || unsettled ()
  let before = choice.file.file
  for _ in 0..2 {
    if reread then read root folder
    if looking then return
    let known = q.what == Create || q.base == now.edition
    now.failure = if now.status != fs.Ok then now.status else if known then write root q.name q.text else fs.Conflict
    if now.failure == fs.Ok && choice.file.file != before && folder.len > 0 then read root folder
    if now.failure != fs.Conflict || !known then return
    reread = true
  }
}

fn read root ref std.fs.Root, folder str = {
  use std.fs
  seen = None
  let connected, access = connect root fs.Ordinary 1
  now.status = connected
  if let session = access then {
    var s = session
    if unsettled () then {
      let made = fs.recover (ref s) choice.request
      if made.status == fs.Ok then choose made.info else if made.status == fs.Missing then choice = Choice { } else {
        now.status = made.status
        return
      }
      commit choice
    }
    if folder.len > 0 then now.status = list (ref s) folder
    if choice.file.file == 0 || now.status != fs.Ok then return
    let file = fs.lookup (ref s) choice.file.file
    now.status = file.status
    if file.status != fs.Ok then return
    var fresh = buffer LIMIT byte
    let loaded = body (ref s) file (ref fresh)
    let _ = fs.close (ref s) file.file 0 { }
    if loaded != fs.CrossFilesystem then seen = Some file.info.revision
    if loaded == fs.Ok || loaded == fs.Invalid || loaded == fs.Conflict then accept loaded fresh file.info.revision else now.status = loaded
  }
}

-- A folder nobody has made yet is empty. Aliases and folders are no
-- documents. A long name is cut before a character, never inside one.
fn list s ref std.fs.Session, folder str -> std.fs.Status = {
  use std.fs
  trim now.shelf
  now.more = false
  let parent = fs.open s folder fs.READ (fs.any ())
  if parent.status == fs.Missing then return fs.Ok
  if parent.status != fs.Ok then return parent.status
  let entries = fs.list s parent.file
  let _ = fs.close s parent.file 0 { }
  if entries.status != fs.Ok then return entries.status
  loop {
    let row = fs.next s entries.file
    if row.status != fs.Ok then break
    let _ = fs.close s row.file 0 { }
    now.filesystem = row.info.filesystem
    if !fs.hasblob row.info then continue
    if now.shelf.len == SHELF then {
      now.more = true
      break
    }
    var entry = Entry { file = row.info.file }
    var end = look.min row.count 48
    while end > 0 && end < row.count && row.data[end] & 192 == 128 { end = end - 1 }
    for c in row.data[0..end] { push entry.name c }
    push now.shelf entry
  }
  let _ = fs.close s entries.file 0 { }
  fs.Ok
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

-- A text that cannot be used is empty here, and every such file a new
-- edition.
fn accept readable std.fs.Status, fresh str, at_revision std.fs.Token = {
  if readable != std.fs.Ok || now.readable != readable || !std.ap.equal now.text fresh then now.edition = now.edition + 1
  now.readable = readable
  trim now.text
  for c in fresh { push now.text c }
  revision = at_revision
}

-- A reply lost after publication leaves its receipt. Read that before
-- telling the person the change was not saved.
fn write root ref std.fs.Root, name str, fresh str -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  var result = fs.Result { }
  for attempt in 0..2 {
    let connected, access = connect root fs.Ordinary 1
    if let session = access then {
      var s = session
      result = if attempt == 0 then publish (ref s) name fresh id else fs.recover (ref s) id
    } else return connected
    if attempt == 1 && result.status == fs.Missing then return fs.Offline
    if result.status != fs.Offline then break
  }
  if result.status == fs.Missing then now.status = fs.Missing
  if result.status != fs.Ok then return result.status
  if choice.file.file != result.info.file then {
    choose result.info
    commit choice
  }
  seen = Some result.info.revision
  accept fs.Ok fresh result.info.revision
  fs.Ok
}

fn publish s ref std.fs.Session, name str, fresh str, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  let w = if choice.file.file != 0 then fs.replace s choice.file revision else create s name id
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
-- a restart can find the file it made. An existing file is someone's.
fn create s ref std.fs.Session, name str, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  choice = Choice { request = id }
  commit choice
  var made = fs.Result { status = fs.Occupied }
  for n in 1..10 {
    var path = buffer 72 byte
    for c in name { push path c }
    if n > 1 then for c in look.num " " n { push path c }
    made = fs.open s path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if made.status != fs.Occupied then break
  }
  made
}
