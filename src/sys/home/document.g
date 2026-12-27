-- One setting's text file, kept for a desktop. One coroutine keeps all of
-- a desktop's documents. It does what their pages ask, one request at a
-- time, and between requests waits for another hand to change a file. What
-- a text means is up to the page that reads it.
const LIMIT int = 2048

-- The documents a desktop has. The theme is the one its page has open.
const CLOCK int = 0

const COLORS int = 1
const THEME int = 2
const COUNT int = 3

type Kind = enum#u32 Read#0 | Save#1 | Create#2 | Open#3

-- A save replaces the whole text of the edition it was made from. A
-- document without a file is created at name, or at the next free one.
-- Open changes to another file.
type Ask = rec
  what Kind,
  turn int,
  base int,
  file std.fs.FileRef,
  name buffer 64 byte,
  text buffer LIMIT byte

-- What else is in the folder the document belongs to, to choose from.
const SHELF int = 16

type Entry = rec file int, name buffer 48 byte

-- Which file this desktop uses. Before the first save there is none. A
-- request without a file is a creation whose receipt has yet to be read.
type Choice = rec file std.fs.FileRef, request std.fs.RequestId

-- What was last found. The edition counts the texts read or saved. A file
-- that cannot be used as text is readable when repaired: Invalid is no
-- short text and Conflict two versions of it. A save must replace the
-- revision. The one to wait against, usable or not, is seen. Waiting
-- against an older one returns at once, so a file that cannot be found has
-- none. Neither has one that became an alias, whose target this cannot
-- wait for.
type State = rec
  text buffer LIMIT byte,
  edition int,
  file std.fs.FileRef,
  request std.fs.RequestId,
  status std.fs.Status,
  readable std.fs.Status,
  failure std.fs.Status,
  revision std.fs.Token,
  seen opt std.fs.Token,
  filesystem arr 16 byte,
  shelf buffer SHELF Entry,
  more bool

-- ---- The page's end ----
-- The base is the edition a draft was made from, so a draft can never be
-- saved over a text the page has not shown. Others counts the texts that
-- came from elsewhere. One that is not open has no files.
type Link = rec
  now State,
  base int,
  others int,
  failure std.fs.Status,
  busy bool,
  saving bool,
  which int,
  open bool,
  lost bool

-- News answers no request. Another hand changed the file. A document whose
-- earlier choice could not be read has no state.
type Answer = rec
  which int,
  turn int,
  news bool,
  state opt State

-- What a page wants of its document. The turn tells an answer from one to
-- a page that has closed since. A page that opens starts afresh.
type Want = rec
  open bool,
  fresh bool,
  turn int,
  ask opt Ask

global wants arr COUNT Want

-- The desktop's files, for its documents and for a program that opens one.
type Volume = rec
  root opt std.fs.Root,
  wake opt wchan bool,
  answers opt rchan Answer,
  keeping opt task int

global volume Volume

fn start root std.fs.Root = {
  let wake, wakes = channel bool 1
  let tell, answers = channel Answer 1
  volume.wake = Some wake
  volume.answers = Some answers
  volume.keeping = Some (spawn coro keeper std.fs.Root { clone root.tx } wakes tell)
  volume.root = Some root
}

fn begin l ref Link, which int = {
  l.which = which
  l.busy = false
  l.open = true
  wants[which].open = true
  wants[which].fresh = true
  reread l
}

fn finish l ref Link = {
  wants[l.which].open = false
  wants[l.which].ask = None
  wake ()
}

-- One wake is enough for any number of wants.
fn wake = select {
  send volume.wake true _ => { }
  default => { }
}

fn ready -> bool = if volume.root then true else false
fn available l ref Link -> bool = l.open && !l.lost
fn reread l ref Link = submit l { base = l.base }
fn open l ref Link, file int = submit l { what = Open, base = l.base, file = std.fs.FileRef { l.now.filesystem, file } }

fn save l ref Link, what Kind, name str, text str = {
  var q = Ask { what = what, base = l.base }
  for c in name { push q.name c }
  for c in text { push q.text c }
  submit l q
}

fn submit l ref Link, q Ask = {
  if l.busy || !available l then return
  let want = ref wants[l.which]
  want.turn = want.turn + 1
  var asked = q
  asked.turn = want.turn
  want.ask = Some asked
  l.busy = true
  l.saving = q.what == Save || q.what == Create
  wake ()
  std.ui.again ()
}

-- Whether the answer is a save's, whose result is then l.failure.
fn answered l ref Link, a Answer -> bool = {
  if !l.open || !a.news && a.turn != wants[a.which].turn then return false
  std.ui.again ()
  if let state = a.state then {
    if state.edition != l.now.edition && (a.news || !l.saving || state.failure != std.fs.Ok) then l.others = l.others + 1
    l.now = state
    if a.news then return false
    let saving = l.saving
    if saving then {
      l.failure = state.failure
      if l.failure == std.fs.Ok then l.base = state.edition
    }
    l.busy = false
    l.saving = false
    return saving
  }
  l.busy = false
  l.saving = false
  l.lost = true
  false
}

fn unsettled now ref State -> bool = now.file.file == 0 && now.request.client != 0

-- Open the document in the text editor. The page follows its saves.
fn edit l ref Link, window int, title str = {
  if let root = lend (ref volume) then launch.edit window views.PERSONAL root l.now.file title "" { }
}

fn lend held ref Volume -> opt std.fs.Root = {
  if let root = held.root then {
    let tx = clone root.tx
    held.root = Some root
    return Some std.fs.Root { tx }
  }
  None
}

-- ---- The coroutine ----
-- A wait is a session whose reply has yet to come. Dropping it gives the
-- session back for the next operation. When a wait or a read fails, the
-- file is looked at again when due. There can be nothing to wait for:
-- the bytes of a revision from another device can arrive after it, and that
-- is no change. A file that is gone is only looked for on request.
type Paper = rec
  now State,
  tx opt wchan std.fs.Request,
  rx opt rchan std.fs.Reply,
  due opt MonoTime,
  look bool

const REST Duration = 2sec

global papers arr COUNT Paper

fn keeper given std.fs.Root, wakes rchan bool, out wchan Answer -> int = {
  var root = given
  loop {
    var soonest = monotime () + REST
    var tired = false
    for which in 0..COUNT {
      let want = ref wants[which]
      let paper = ref papers[which]
      if want.fresh then {
        if !choices[which].read then recall which
        want.fresh = false
        paper.now = State { file = choices[which].choice.file, request = choices[which].choice.request }
      }
      let ask = want.ask
      want.ask = None
      if ask then paper.look = true
      if let due = paper.due then if monotime () >= due then paper.look = true
      if paper.look || !want.open then {
        paper.tx = None
        paper.rx = None
        paper.due = None
        paper.look = false
        if want.open then if let done = answer (ref root) which ask then if !send out done then return 0
      }
      if !want.open then continue
      if paper.due then { } else if !follow (ref root) which then rest which
      if let due = paper.due then {
        tired = true
        if due < soonest then soonest = due
      }
    }
    select {
      recv wakes _ => { }
      recv papers[CLOCK].rx reply => heard CLOCK reply
      recv papers[COLORS].rx reply => heard COLORS reply
      recv papers[THEME].rx reply => heard THEME reply
      until (if tired then Some soonest else None) => { }
    }
  }
}

-- Each document has its own time to be looked at again, which what the
-- others do cannot put off.
fn rest which int = { papers[which].due = Some (monotime () + REST) }

fn heard which int, reply opt std.fs.Reply = {
  papers[which].tx = None
  papers[which].rx = None
  if let r = reply then if !waits r.status then {
    papers[which].look = true
    return
  }
  rest which
}

fn waits status std.fs.Status -> bool = status != std.fs.Ok && status != std.fs.Missing

-- Whether the wait is asked for, or there is nothing to wait for.
fn follow root ref std.fs.Root, which int -> bool = {
  let paper = ref papers[which]
  if paper.rx then return true
  if let known = paper.now.seen then {
    let _, access = connect root std.fs.ReadOnly paper.now.file.file
    if let session = access then {
      var s = session
      let sent = std.fs.follow (ref s) papers[which].now.file known
      papers[which].tx = s.tx
      papers[which].rx = s.rx
      return sent
    }
    return false
  }
  true
}

-- Without a free session the file was not looked at, so there is no news
-- and the last reading stands, with the revision to wait against.
fn answer root ref std.fs.Root, which int, ask opt Ask -> opt Answer = {
  let news = if ask then false else true
  let q = if let asked = ask then asked else Ask { }
  if !choices[which].read then return Some Answer { which = which, turn = q.turn }
  var now = papers[which].now
  perform (ref now) root which q (if which == THEME then appearance.FOLDER else "")
  if waits now.status then rest which
  if news && now.status == std.fs.Full then return None
  papers[which].now = now
  Some Answer { which, q.turn, news, Some now }
}

-- The session just dropped can be the last one the service
-- has. It is free again on the service's next turn, so ask a few times.
fn connect root ref std.fs.Root, access std.fs.Access, file int -> std.fs.Status, opt std.fs.Session = {
  for _ in 0..8 {
    let status, session = std.fs.connect root access (arr 32 byte) file
    if status != std.fs.Full then return status, session
  }
  return std.fs.Full, None
}

-- A document's choice used to be in the store of a cell with its name.
-- Read that store when the document is first opened, so that no desktop
-- forgets its files. One that could not be read is tried again the next
-- time the document is opened.
persist choice Choice

-- The root's name in those stores is relative to this program's entry, so
-- only the program that kept them can read them.
fn main out wchan Choice = { let _ = send out choice }

-- What a document has kept, once its earlier store has been read.
type Kept = rec read bool, choice Choice

persist choices arr COUNT Kept

fn recall which int = {
  let out, held = channel Choice 1
  let _ = match which {
    CLOCK => spawn prog main "clock" out
    COLORS => spawn prog main "appearance" out
    _ => spawn prog main "theme" out
  }
  if let earlier = recv held then {
    choices[which] = Kept { true, earlier }
    commit choices
  }
}

-- Return means durable. The table has all the documents' choices, each
-- as it was last kept, never one a request is still deciding.
fn keep which int, now ref State = {
  choices[which] = Kept { true, Choice { now.file, now.request } }
  commit choices
}

-- Each request opens a session and gives it back. The open drawings can
-- hold most of the service's ten. Settle a creation of unknown
-- outcome before saving again, or it makes two files. A rename changes
-- the revision too. When the text is still the one the draft was made
-- from there is nothing to ask the person, so save over it once more.
-- When the document cannot be made, a later save starts from its text.
fn perform now ref State, root ref std.fs.Root, which int, q Ask, folder str = {
  use std.fs
  if q.what == Create || q.what == Open then {
    now.file = q.file
    now.request = fs.RequestId { }
    if q.what == Open then keep which now
    trim now.text
    for c in q.text { push now.text c }
    now.edition = now.edition + 1
    now.readable = fs.Ok
    now.status = fs.Ok
  }
  let looking = q.what == Read || q.what == Open
  var reread = looking || unsettled now
  let before = now.file.file
  for _ in 0..2 {
    if reread then read now root which folder
    if looking then return
    let known = q.what == Create || q.base == now.edition
    now.failure = if now.status != fs.Ok then now.status else if known then write now root which q.name q.text else fs.Conflict
    if now.failure == fs.Ok && now.file.file != before && folder.len > 0 then read now root which folder
    if now.failure != fs.Conflict || !known then return
    reread = true
  }
}

fn read now ref State, root ref std.fs.Root, which int, folder str = {
  use std.fs
  now.seen = None
  let connected, access = connect root fs.Ordinary 1
  now.status = connected
  if let session = access then {
    var s = session
    if unsettled now then {
      let made = fs.recover (ref s) now.request
      if made.status == fs.Ok then choose now made.info else if made.status == fs.Missing then now.request = fs.RequestId { } else {
        now.status = made.status
        return
      }
      keep which now
    }
    if folder.len > 0 then now.status = list now (ref s) folder
    if now.file.file == 0 || now.status != fs.Ok then return
    let file = fs.lookup (ref s) now.file.file
    now.status = file.status
    if file.status != fs.Ok then return
    var fresh = buffer LIMIT byte
    let loaded = body (ref s) file now.file (ref fresh)
    let _ = fs.close (ref s) file.file 0 { }
    if loaded != fs.CrossFilesystem then now.seen = Some file.info.revision
    if loaded == fs.Ok || loaded == fs.Invalid || loaded == fs.Conflict then accept now loaded fresh file.info.revision else now.status = loaded
  }
}

-- A folder nobody has made yet is empty. Aliases and folders are no
-- documents. A long name is cut before a character, never inside one.
fn list now ref State, s ref std.fs.Session, folder str -> std.fs.Status = {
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

fn choose now ref State, info std.fs.FileInfo = {
  now.file = std.fs.FileRef { info.filesystem, info.file }
  now.request = std.fs.RequestId { }
}

-- Two unmerged versions of the file are a conflict to resolve in the
-- file, never a silent pick.
fn body s ref std.fs.Session, file std.fs.Result, choice std.fs.FileRef, out ref buffer LIMIT byte -> std.fs.Status = {
  use std.fs
  if file.info.file != choice.file || !std.ap.equal file.info.filesystem choice.filesystem then return fs.CrossFilesystem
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
fn accept now ref State, readable std.fs.Status, fresh str, at_revision std.fs.Token = {
  if readable != std.fs.Ok || now.readable != readable || !std.ap.equal now.text fresh then now.edition = now.edition + 1
  now.readable = readable
  trim now.text
  for c in fresh { push now.text c }
  now.revision = at_revision
}

-- A reply lost after publication leaves its receipt. Read that before
-- telling the person the change was not saved.
fn write now ref State, root ref std.fs.Root, which int, name str, fresh str -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  var result = fs.Result { }
  for attempt in 0..2 {
    let connected, access = connect root fs.Ordinary 1
    if let session = access then {
      var s = session
      result = if attempt == 0 then publish now (ref s) which name fresh id else fs.recover (ref s) id
    } else return connected
    if attempt == 1 && result.status == fs.Missing then return fs.Offline
    if result.status != fs.Offline then break
  }
  if result.status == fs.Missing then now.status = fs.Missing
  if result.status != fs.Ok then return result.status
  if now.file.file != result.info.file then {
    choose now result.info
    keep which now
  }
  now.seen = Some result.info.revision
  accept now fs.Ok fresh result.info.revision
  fs.Ok
}

fn publish now ref State, s ref std.fs.Session, which int, name str, fresh str, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  let w = if now.file.file != 0 then fs.replace s now.file now.revision else create now s which name id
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
fn create now ref State, s ref std.fs.Session, which int, name str, id std.fs.RequestId -> std.fs.Result = {
  use std.fs
  now.file = fs.FileRef { }
  now.request = id
  keep which now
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
