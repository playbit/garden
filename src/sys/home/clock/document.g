-- The cell that keeps one desktop's Clock document. It alone knows which
-- file that is and talks to the filesystem. Home shows what it answers.
type Start = rec root std.fs.Root, asks rchan Ask, answers wchan State

-- Which file this desktop uses. Before the first save there is none. A
-- request without a file is a creation whose receipt has yet to be read.
type Choice = rec file std.fs.FileRef, request std.fs.RequestId

persist choice Choice

-- The bytes last read or saved and the revision a save must replace.
global text buffer LIMIT byte

global revision std.fs.Token
global now State

-- The revision to wait against, usable or not. Waiting against an older
-- one returns at once, so a file that cannot be found has none.
global seen opt std.fs.Token

-- Between requests this waits for another hand to change the file.
-- Dropping the wait gives its session back for the next operation. The
-- read after it says what is wrong with the file. When the wait itself
-- failed, the next one is after the next request.
fn main start Start = {
  use std.fs
  var root = fs.Root { clone start.root.tx }
  loop {
    let woke, wakes = channel fs.Status 1
    let task = if let known = seen then Some (spawn coro watch fs.Root { clone root.tx } choice.file known (clone woke)) else None
    var why = fs.Ok
    let asked = select {
      recv start.asks next => if let q = next then Some q else return
      recv wakes reason => {
        why = try reason
        None
      }
    }
    drop task
    now.news = if asked then false else true
    if let q = asked then perform (ref root) q else read (ref root)
    if why != fs.Ok && why != fs.Missing then seen = None
    now.file = choice.file
    now.unsettled = unsettled ()
    if !send start.answers now then return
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
-- hold all but one of the service's eight. Settle a creation of unknown
-- outcome before saving again, or it makes two files. A rename changes
-- the revision too. When the text is still the one the draft was made
-- from there is nothing to ask the person, so save over it once more.
fn perform root ref std.fs.Root, q Ask = {
  use std.fs
  if q.what == Create then {
    choice = Choice { }
    trim text
    now.problem = Fine
    now.status = fs.Ok
  }
  var reread = q.what == Read || unsettled ()
  for _ in 0..2 {
    if reread then read root
    if q.what == Read then return
    let known = q.what == Create || q.base == now.edition && (now.problem == Fine || q.what == Replace)
    now.failure = if now.status != fs.Ok then now.status else if known then write root q.value else fs.Conflict
    if now.failure != fs.Conflict || !known then return
    reread = true
  }
}

fn read root ref std.fs.Root = {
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
    if choice.file.file == 0 then return
    let file = fs.lookup (ref s) choice.file.file
    now.status = file.status
    if file.status != fs.Ok then return
    seen = Some file.info.revision
    var fresh = buffer LIMIT byte
    let loaded = body (ref s) file (ref fresh)
    let _ = fs.close (ref s) file.file 0 { }
    if loaded == fs.Ok then return accept fresh file.info.revision
    if loaded != fs.Invalid && loaded != fs.Conflict then now.status = loaded else {
      trim text
      now.edition = now.edition + 1
      revision = file.info.revision
      now.problem = if loaded == fs.Conflict then Both else Text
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
  if !std.ap.equal text fresh then now.edition = now.edition + 1
  trim text
  for c in fresh { push text c }
  revision = at_revision
  now.problem = p.problem
  now.line = p.line
  if p.problem == Fine then now.offset = p.offset
}

-- A reply lost after publication leaves its receipt. Read that before
-- telling the person the change was not saved.
fn write root ref std.fs.Root, value int -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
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
  if result.status == fs.Missing then now.status = fs.Missing
  if result.status != fs.Ok then return result.status
  if choice.file.file != result.info.file then {
    choose result.info
    commit choice
  }
  seen = Some result.info.revision
  accept fresh result.info.revision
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
