-- What agents ask of one branch's files (cell/agent.h, AGENT_THREAD_FILES),
-- done in the project's own cell. Home checked that a person allowed it
-- before it sent the order. Every path is looked up from the branch's root,
-- and std.fs refuses one that leads out of it.

-- The save that is arriving, which takes memory only until it is done. A
-- cell that ends loses it, and then the next piece does not follow and is
-- refused.
type Draft = rec
  arriving bool,
  branch int,
  ask std.gateway.ThreadFiles,
  path buffer std.gateway.THREAD_PATH_MAX byte,
  bytes buffer byte

global draft Draft

-- An exact revision stays open for a moment after a read, since an export
-- reads thousands of files of one, and opening it takes a look at them all.
-- It was found in the history of this branch, and only this one is given it.
-- What failed may have left handles, so then it is closed.
type Exact = rec
  branch int,
  digest std.fs.Digest,
  session opt std.fs.Session,
  left opt MonoTime

const STAYS Duration = 2sec

-- A count, a size, or why not.
fn perform root ref std.fs.Root, exact ref Exact, order Order, project int, events wchan Event -> int = {
  use std.gateway std.ap
  let path = order.text[0..int order.ask.path]
  let piece = order.text[path.len..order.text.len]
  if order.ask.op == u32 gateway.FilesSave then {
    let held = take order path piece
    if held != order.ask.size then return held
  }
  let named = order.ask.op != u32 gateway.FilesSave && !ap.equal order.ask.digest (arr 32 byte)
  if !named || exact.branch != order.branch || !ap.equal order.ask.digest exact.digest then leave exact
  let open = if let _ = exact.left then true else false
  if !open then {
    use std.fs
    let access = if order.ask.op == u32 gateway.FilesSave then fs.Ordinary else fs.ReadOnly
    let status, grant = if named then past root order.branch order.ask.digest else fs.connect root access (fs.branchview order.branch) 1
    if status == fs.Missing && !named then return gateway.FILES_CLOSED
    if named && status == fs.Conflict then return gateway.FILES_APART
    if status != fs.Ok then return answer (crowded status)
    exact.session = grant
  }
  if let held = exact.session then {
    leave exact
    var s = held
    let made = if order.ask.op == u32 gateway.FilesSave then save (ref s) path order.ask project events else if order.ask.op == u32 gateway.FilesRead then read (ref s) path project events else if order.ask.op == u32 gateway.FilesRevision then revision (ref s) project events else list (ref s) path project events
    if named && made >= 0 then {
      exact.session = Some s
      exact.branch = order.branch
      exact.digest = order.ask.digest
      exact.left = Some (monotime () + STAYS)
    }
    return made
  }
  gateway.FILES_OFFLINE
}

-- A revision that the branch shows or has grown from. A name can be guessed,
-- and one of another branch, or of what this one never had, is Missing.
-- Conflict says that more saves were made apart there than one revision joins.
fn past root ref std.fs.Root, branch int, digest std.fs.Digest -> std.fs.Status, opt std.fs.Session = {
  use std.fs std.ap
  let status, grant = fs.exact root digest
  if status != fs.Ok then return status, None
  var s = try grant
  let read, bytes = fs.revision (ref s)
  if read != fs.Ok then return read, None
  if !ap.equal (sha256 bytes) digest then return fs.Missing, None
  let opened, whole = fs.readonly root 1
  if opened != fs.Ok then return opened, None
  var c = try whole
  let shown, now = fs.selected (ref c) branch
  if shown != fs.Ok then return (if shown == fs.Full then fs.Conflict else shown), None
  let known, both = fs.common (ref c) now bytes
  if known != fs.Ok then return known, None
  if !ap.equal both bytes then return fs.Missing, None
  return fs.Ok, Some s
}

fn leave exact ref Exact = {
  exact.session = None
  exact.left = None
}

fn answer status std.fs.Status -> int = {
  use std.fs std.gateway
  match status {
    fs.Ok => 0
    fs.Missing => gateway.FILES_MISSING
    fs.Invalid => gateway.FILES_INVALID
    fs.Conflict => gateway.FILES_CONFLICT
    fs.Occupied => gateway.FILES_EXISTS
    fs.Full => gateway.FILES_FULL
    fs.Denied => gateway.FILES_DENIED
    fs.Busy => gateway.FILES_BUSY
    _ => gateway.FILES_OFFLINE
  }
}

-- The name of all that the branch shows now. A list or a read with it is of
-- exactly that, whatever is saved meanwhile. What devices saved apart has no
-- such name until a later save on the branch holds it all.
fn revision s ref std.fs.Session, project int, events wchan Event -> int = {
  let status, bytes = std.fs.revision s
  if status == std.fs.Full || bytes.len > 32 then return std.gateway.FILES_APART
  if status != std.fs.Ok then return answer status
  var e = Event { project = project, kind = Piece }
  for b in sha256 bytes { push e.text b }
  if send events e then 0 else std.gateway.FILES_OFFLINE
}

-- An alias is listed by its own name, as what it leads to. A file can have
-- entries of its own, which a directory elsewhere cannot, so that is said.
fn list s ref std.fs.Session, path str, project int, events wchan Event -> int = {
  use std.fs std.gateway
  var folder = fs.any ()
  if path.len > 0 then {
    let f = fs.open s path fs.READ (fs.any ())
    if f.status != fs.Ok then return answer f.status
    if fs.hasblob f.info then return gateway.FILES_KIND
    folder = f.file
  }
  let it = fs.list s folder
  if it.status != fs.Ok then return answer it.status
  for n in 0..gateway.FILES_ENTRIES + 1 {
    let row = fs.next s it.file
    if row.status == fs.End then {
      let _ = fs.close s it.file 0 { }
      if path.len > 0 then { let _ = fs.close s folder 0 { } }
      return n
    }
    if row.status != fs.Ok then return answer row.status
    if n == gateway.FILES_ENTRIES then break
    var info = row.info
    if let to = info.alias then {
      let f = fs.lookup s to.file
      info = f.info
      if f.status == fs.Ok then { let _ = fs.close s f.file 0 { } }
    }
    var both = false
    if fs.hasblob info then {
      let inside = fs.list s row.file
      if inside.status != fs.Ok then return answer inside.status
      let one = fs.next s inside.file
      both = one.status == fs.Ok
      if !both && one.status != fs.End then return answer one.status
      if both then { let _ = fs.close s one.file 0 { } }
      let _ = fs.close s inside.file 0 { }
    }
    var e = Event { project = project, kind = Piece, folder = (if both then 2 else if info.file != 0 && !fs.hasblob info then 1 else 0), size = (if fs.hasblob info then load int info.descriptor 8 else 0) }
    for b in row.data[0..row.count] { push e.text b }
    if !send events e then return gateway.FILES_OFFLINE
    let closed = fs.close s row.file 0 { }
    if closed.status != fs.Ok then return answer closed.status
  }
  gateway.FILES_LARGE
}

-- One handle reads it all, so every piece is of the same revision. Only
-- different texts saved apart wait for a person, as on the file's page.
fn read s ref std.fs.Session, path str, project int, events wchan Event -> int = {
  use std.fs std.gateway
  let f = fs.open s path fs.READ (fs.any ())
  if f.status != fs.Ok then return answer f.status
  if !fs.hasblob f.info then return gateway.FILES_KIND
  let one = text_editor.document.alone s f
  if one == fs.Conflict then return gateway.FILES_APART
  if one != fs.Ok then return answer one
  let size = load int f.info.descriptor 8
  if size > gateway.THREAD_FILE_MAX then return gateway.FILES_LARGE
  if size == 0 && !send events Event { project = project, kind = Piece, token = f.info.revision } then return gateway.FILES_OFFLINE
  var offset = 0
  while offset < size {
    var window = fs.maprange s f.file offset fs.WINDOW
    if window.status != fs.Ok then return answer window.status
    if window.count <= 0 then return answer fs.Damaged
    let memory = if let m = window.memory then m else return answer fs.Damaged
    let bytes = if let b = map memory then b else return gateway.FILES_FULL
    var pos = 0
    while pos < window.count {
      let end = look.min window.count (pos + gateway.THREAD_PIECE_MAX)
      var e = Event { project = project, kind = Piece, token = f.info.revision, size = size }
      for b in bytes[pos..end] { push e.text b }
      if !send events e then return gateway.FILES_OFFLINE
      pos = end
    }
    offset = offset + window.count
  }
  let _ = fs.close s f.file 0 { }
  size
}

-- Between two pieces of a save the draft stays.
fn release = { if !draft.arriving then trim draft.bytes }

-- How much of the file is here, or why this piece does not follow the last.
fn take order Order, path str, piece str -> int = {
  let q = order.ask
  let d = ref draft
  if q.offset == 0 then {
    d.arriving = true
    d.branch = order.branch
    d.ask = q
    trim d.path
    for b in path { push d.path b }
    trim d.bytes
  }
  let same = d.arriving && d.branch == order.branch && d.ask.size == q.size && std.fs.same d.ask.revision q.revision && std.ap.equal d.ask.digest q.digest && std.ap.equal d.path path
  if !same || d.bytes.len != q.offset then return std.gateway.FILES_BUSY
  for b in piece { push d.bytes b }
  if d.bytes.len < q.size then return d.bytes.len
  d.arriving = false
  if std.ap.equal (sha256 d.bytes) q.digest then q.size else std.gateway.FILES_INVALID
}

-- Whether Source takes a G file of this path under the G source
-- (apps/source_directory.h and tree_ns in lang/tree.c). One that it does not
-- take would stop every Run and Review of the branch, and nothing here
-- deletes files. Any other file is no part of a build until a constant names it.
fn buildable path str -> bool = {
  if !code path then return true
  if path.len > 8 && std.ap.equal path[0..7] "prelude" && (path[7] == 47 || path.len == 9) then return false
  let end = path.len - 2
  if end == 0 || path[end - 1] == 47 then return false
  var start = 0
  var parts = 1
  for i in 0..path.len {
    let c = path[i]
    if c == 47 then {
      start = i + 1
      parts = parts + 1
    } else if i < end && !(c >= 97 && c <= 122) && (i == start || !(c >= 48 && c <= 57 || c == 95)) then return false
    if parts > 8 || i < end && i - start >= 64 then return false
  }
  true
}

fn code path str -> bool = path.len >= 2 && std.ap.equal path[path.len - 2..path.len] ".g"

-- The draft's count bytes at start, to hand over.
fn drafted start int, count int -> opt cap Memory = {
  let out = try memcreate (relay.pages count)
  var pos = 0
  while pos < count {
    let end = look.min count (pos + 65536)
    if !memwrite out pos draft.bytes[start + pos..start + end] then return None
    pos = end
  }
  Some out
}

-- The whole file at once, and only over the revision that the agent read. A
-- save that is cut off leaves the file as it was.
fn save s ref std.fs.Session, path str, q std.gateway.ThreadFiles, project int, events wchan Event -> int = {
  use std.fs std.gateway
  let new = fs.same q.revision (fs.any ())
  if new then {
    let top = sys.review.project.root s
    let inside = top.len == 0 || path.len > top.len && std.ap.equal path[0..top.len] top[0..top.len] && path[top.len] == 47
    let start = if top.len > 0 then top.len + 1 else 0
    if inside && !buildable path[start..path.len] then return gateway.FILES_NAME
    for i in 0..path.len {
      if path[i] == 47 then {
        let above = fs.open s path[0..i] fs.READ (fs.any ())
        if above.status == fs.Ok && fs.hasblob above.info then return gateway.FILES_KIND
        if above.status == fs.Ok then { let _ = fs.close s above.file 0 { } }
      }
    }
  }
  let mode = if new then fs.WRITE + fs.EXCLUSIVE else fs.WRITE
  let f = fs.open s path mode q.revision
  if f.status != fs.Ok then return answer f.status
  var offset = 0
  while offset < q.size {
    let n = look.min fs.WINDOW (q.size - offset)
    let part = if let m = drafted offset n then m else return gateway.FILES_FULL
    let status, count = fs.writememory s f.file offset part n
    if status != fs.Ok || count != n then return answer status
    offset = offset + n
  }
  let done = fs.close s f.file fs.SYNC (std.session.request ())
  if done.status == fs.Missing then return gateway.FILES_CLOSED
  if done.status != fs.Ok then return answer done.status
  let _ = send events Event { project = project, kind = Piece, token = done.info.revision, size = q.size }
  q.size
}
