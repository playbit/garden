-- A new project from a directory on the computer that runs Garden, such as
-- Garden's own source (docs/home.md). The files go into a branch that Home
-- does not list, one folder in a save. Main gets all of them at the end in one
-- step, so nobody sees a part of the directory. Starting again drops what an
-- earlier attempt left.

-- The branch that is being filled, its first revision, which names this
-- import, and the digest of the empty Main under it.
type Work = rec branch int, begun std.fs.Token, main std.fs.Digest

global work Work

const PLACE str = "import"

fn perform root ref std.fs.Root, order Order, project int, events wchan Event -> int = {
  let q = order.ask
  let path = order.text[0..int q.path]
  let piece = order.text[path.len..order.text.len]
  if q.op == u32 std.gateway.FilesBegin then {
    let status = begin root
    if status != std.fs.Ok then return edit.answer status
    return if send events Event { project = project, kind = Piece, token = work.begun } then 0 else std.gateway.FILES_OFFLINE
  }
  if work.branch == 0 || !std.fs.same q.revision work.begun then return std.gateway.FILES_CONFLICT
  if q.op == u32 std.gateway.FilesPublish then return publish root project events
  let held = edit.take order path piece
  if held != q.size then return held
  let end = split path
  edit.answer (place root path[look.min path.len (end + 1)..path.len])
}

-- Where the project's name ends in a path.
fn split path str -> int = {
  for i in 0..path.len { if path[i] == 47 then return i }
  path.len
}

fn begin root ref std.fs.Root -> std.fs.Status = {
  use std.fs std.fs.pack
  work = Work { }
  let seen, main = fs.branch root fs.MAIN
  if seen != fs.Ok then return crowded seen
  var m = try main
  let list = fs.list (ref m) (fs.any ())
  if list.status != fs.Ok then return list.status
  let row = fs.next (ref m) list.file
  if row.status != fs.End then return if row.status == fs.Ok then fs.Occupied else row.status
  let status, grant = fs.session root
  if status != fs.Ok then return crowded status
  var s = try grant
  let left = fs.open (ref s) PLACE fs.READ (fs.any ())
  if left.status == fs.Ok then {
    if fs.hasblob left.info then return fs.Occupied
    let gone = fs.delete (ref s) left.file (std.session.request ())
    if gone.status != fs.Ok then return gone.status
  } else if left.status != fs.Missing then return left.status
  let read, bytes = fs.selected (ref s) fs.MAIN
  if read != fs.Ok then return read
  var p = pack.Pack { }
  pack.begin (ref p)
  let _ = pack.file (ref p) (pack.folder (ref p) (-1) "") "candidate" bytes
  let folder = fs.lookup (ref s) 1
  let made = pack.send (ref s) (ref p) folder PLACE (std.session.request ())
  if made.status != fs.Ok then return made.status
  let f = fs.open (ref s) "import/candidate" fs.READ (fs.any ())
  if f.status == fs.Ok then work = Work { f.info.file, f.info.revision, sha256 bytes }
  f.status
}

-- One save adds the draft at a new place.
fn place root ref std.fs.Root, path str -> std.fs.Status = {
  use std.fs
  var p = fs.pack.Pack { }
  let filled = fill (ref p)
  if filled != fs.Ok then return filled
  let status, grant = fs.branch root work.branch
  if status != fs.Ok then return crowded status
  var s = try grant
  let top = fs.lookup (ref s) 1
  if top.status != fs.Ok then return top.status
  (fs.pack.send (ref s) (ref p) top path (std.session.request ())).status
}

type Open = rec end int, folder int

-- The draft is a set of files (sys.review.file) with their paths under the
-- place, in order. One file with no path is the place itself.
-- Stay in the folders that this path shares with the one before it.
fn fill p ref std.fs.pack.Pack -> std.fs.Status = {
  use std.fs std.fs.pack
  pack.begin p
  let set = edit.draft.bytes[0..edit.draft.bytes.len]
  var open = buffer Open
  var last = 0
  var pos = 0
  while pos < set.len {
    let f = if let f = sys.review.file set pos then f else return fs.Invalid
    let path = set[f.path.start..f.path.end]
    let bytes = set[f.bytes.start..f.bytes.end]
    if path.len == 0 then {
      if pos > 0 || f.next < set.len then return fs.Invalid
      let _ = pack.file p (-1) "" bytes
      return fs.Ok
    }
    if pos == 0 then { let _ = pack.folder p (-1) "" }
    var kept = buffer Open
    for o in open {
      if path.len > o.end && std.ap.equal path[0..o.end + 1] set[last..last + o.end + 1] then push kept o
    }
    open = kept
    last = f.path.start
    var start = if open.len > 0 then open[open.len - 1].end + 1 else 0
    for i in start..path.len {
      if path[i] == 47 then {
        push open Open { i, pack.folder p (inside open) path[start..i] }
        start = i + 1
      }
    }
    if !pack.fits p path[start..path.len] bytes.len then return fs.Full
    let _ = pack.file p (inside open) path[start..path.len] bytes
    pos = f.next
  }
  if p.count > 0 then fs.Ok else fs.Invalid
}

fn inside open view Open -> int = if open.len > 0 then open[open.len - 1].folder else 0

-- Main shows the whole directory from here on. The answer has its revision.
fn publish root ref std.fs.Root, project int, events wchan Event -> int = {
  use std.fs
  let status, grant = fs.session root
  if status != fs.Ok then return edit.answer (crowded status)
  var s = try grant
  let read, next = fs.selected (ref s) work.branch
  if read != fs.Ok then return edit.answer read
  let held = fs.lookup (ref s) fs.MAIN
  if held.status != fs.Ok then return edit.answer held.status
  let done = fs.publish (ref s) fs.FileRef { held.info.filesystem, fs.MAIN } work.main next (std.session.request ())
  if done.status != fs.Ok then return edit.answer done.status
  work = Work { }
  let left = fs.open (ref s) PLACE fs.READ (fs.any ())
  if left.status == fs.Ok then { let _ = fs.delete (ref s) left.file (std.session.request ()) }
  var e = Event { project = project, kind = Piece }
  for b in sha256 next { push e.text b }
  if send events e then 0 else std.gateway.FILES_OFFLINE
}
