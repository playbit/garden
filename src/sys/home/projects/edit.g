-- What agents ask of one branch's files (cell/agent.h, AGENT_THREAD_FILES),
-- done in the project's own cell. Home checked that a person allowed it
-- before it sent the order. Every path is looked up from the branch's root,
-- and std.fs refuses one that leads out of it.

-- The save that is arriving. A cell that ends loses it, and then the next
-- piece does not follow and is refused.
type Draft = rec
  branch int,
  ask std.gateway.ThreadFiles,
  path buffer std.gateway.THREAD_PATH_MAX byte,
  bytes buffer std.gateway.THREAD_FILE_MAX byte

global draft Draft

-- A count, a size, or why not.
fn perform root ref std.fs.Root, order Order, project int, events wchan Event -> int = {
  use std.fs std.gateway
  let path = order.text[0..int order.ask.path]
  let piece = order.text[path.len..order.text.len]
  if order.ask.op == u32 gateway.FilesSave then {
    let held = take order path piece
    if held != order.ask.size then return held
  }
  let access = if order.ask.op == u32 gateway.FilesSave then fs.Ordinary else fs.ReadOnly
  let status, grant = fs.connect root access (fs.branchview order.branch) 1
  if status == fs.Missing then return gateway.FILES_CLOSED
  if status != fs.Ok then return refused (crowded status)
  var s = try grant
  if order.ask.op == u32 gateway.FilesSave then save (ref s) path order.ask project events else if order.ask.op == u32 gateway.FilesRead then read (ref s) path project events else list (ref s) path project events
}

fn refused status std.fs.Status -> int = {
  use std.gateway std.fs
  match status {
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

-- An alias is listed by its own name, as what it leads to.
fn list s ref std.fs.Session, path str, project int, events wchan Event -> int = {
  use std.fs std.gateway
  var folder = fs.any ()
  if path.len > 0 then {
    let f = fs.open s path fs.READ (fs.any ())
    if f.status != fs.Ok then return refused f.status
    if fs.hasblob f.info then return gateway.FILES_KIND
    folder = f.file
  }
  let it = fs.list s folder
  if it.status != fs.Ok then return refused it.status
  for n in 0..gateway.FILES_ENTRIES + 1 {
    let row = fs.next s it.file
    if row.status == fs.End then return n
    if row.status != fs.Ok then return refused row.status
    if n == gateway.FILES_ENTRIES then break
    var info = row.info
    if let to = info.alias then {
      let f = fs.lookup s to.file
      info = f.info
      if f.status == fs.Ok then { let _ = fs.close s f.file 0 { } }
    }
    var e = Event { project = project, kind = Piece, folder = info.file != 0 && !fs.hasblob info, size = (if fs.hasblob info then load int info.descriptor 8 else 0) }
    for b in row.data[0..row.count] { push e.text b }
    if !send events e then return gateway.FILES_OFFLINE
    let closed = fs.close s row.file 0 { }
    if closed.status != fs.Ok then return refused closed.status
  }
  gateway.FILES_LARGE
}

-- One handle reads it all, so every piece is of the same revision. Only
-- different texts saved apart wait for a person, as on the file's page.
fn read s ref std.fs.Session, path str, project int, events wchan Event -> int = {
  use std.fs std.gateway
  let f = fs.open s path fs.READ (fs.any ())
  if f.status != fs.Ok then return refused f.status
  if !fs.hasblob f.info then return gateway.FILES_KIND
  let one = text_editor.document.alone s f
  if one == fs.Conflict then return gateway.FILES_APART
  if one != fs.Ok then return refused one
  let size = load int f.info.descriptor 8
  if size > gateway.THREAD_FILE_MAX then return gateway.FILES_LARGE
  var offset = 0
  loop {
    var piece = arr gateway.THREAD_PIECE_MAX byte
    let want = if size - offset < piece.len then size - offset else piece.len
    var n = 0
    while n < want {
      let status, count = fs.read s f.file (offset + n) piece[n..want]
      if status != fs.Ok || count <= 0 then return refused status
      n = n + count
    }
    var e = Event { project = project, kind = Piece, token = f.info.revision, size = size }
    for b in piece[0..n] { push e.text b }
    if !send events e then return gateway.FILES_OFFLINE
    offset = offset + n
    if offset == size then return size
  }
}

-- How much of the file is here, or why this piece does not follow the last.
fn take order Order, path str, piece str -> int = {
  let q = order.ask
  let d = ref draft
  if q.offset == 0 then {
    d.branch = order.branch
    d.ask = q
    trim d.path
    for b in path { push d.path b }
    trim d.bytes
  }
  let same = d.branch == order.branch && d.ask.size == q.size && std.fs.same d.ask.revision q.revision && std.ap.equal d.ask.digest q.digest && std.ap.equal d.path path
  if !same || d.bytes.len != q.offset then return std.gateway.FILES_BUSY
  for b in piece { push d.bytes b }
  if d.bytes.len < q.size then return d.bytes.len
  d.branch = 0
  if std.ap.equal (sha256 d.bytes) q.digest then q.size else std.gateway.FILES_INVALID
}

-- Whether Source takes a file of this name (apps/source_directory.h and
-- tree_ns in lang/tree.c). One that it does not take would stop every Run
-- and Review of the branch, and nothing here deletes files.
fn buildable path str -> bool = {
  let g = code path
  if g && path.len > 8 && std.ap.equal path[0..7] "prelude" && (path[7] == 47 || path.len == 9) then return false
  let end = if g then path.len - 2 else path.len
  var start = 0
  var parts = 1
  for i in 0..path.len {
    let c = path[i]
    if i == start && c == 46 then return false
    if c == 47 then {
      start = i + 1
      parts = parts + 1
    } else if g && i < end && !(c >= 97 && c <= 122) && (i == start || !(c >= 48 && c <= 57 || c == 95)) then return false
    if g && (parts > 8 || i < end && i - start >= 64) then return false
  }
  true
}

fn code path str -> bool = path.len >= 2 && std.ap.equal path[path.len - 2..path.len] ".g"

-- Whether one more file that is not G fits beside what the branch has.
-- Source takes 60 of them (BLOBS_MAX), and bindings is not counted. An
-- alias stops the walk. Source takes no project with one, so no count can
-- make that branch worse.
fn room s ref std.fs.Session, path str -> std.fs.Status = {
  use sys.review.project std.fs
  let walked = project.walk s
  if walked == fs.Invalid then return fs.Ok
  if walked != fs.Ok then return walked
  var others = 0
  for i in project.order {
    let e = project.entries[i]
    let name = project.names[e.start..e.end]
    if std.ap.equal name path then return fs.Occupied
    if !code name && !std.ap.equal name "bindings" then others = others + 1
  }
  if others < 60 then fs.Ok else fs.Full
}

-- The whole file at once, and only over the revision that the agent read. A
-- save that is cut off leaves the file as it was.
fn save s ref std.fs.Session, path str, q std.gateway.ThreadFiles, project int, events wchan Event -> int = {
  use std.fs
  let new = fs.same q.revision (fs.any ())
  if new then {
    if !buildable path then return std.gateway.FILES_NAME
    for i in 0..path.len {
      if path[i] == 47 then {
        let above = fs.open s path[0..i] fs.READ (fs.any ())
        if above.status == fs.Ok && fs.hasblob above.info then return std.gateway.FILES_KIND
        if above.status == fs.Ok then { let _ = fs.close s above.file 0 { } }
      }
    }
    if !code path then {
      let fits = room s path
      if fits != fs.Ok then return refused fits
    }
  }
  let mode = if new then fs.WRITE + fs.EXCLUSIVE else fs.WRITE
  let f = fs.open s path mode q.revision
  if f.status != fs.Ok then return refused f.status
  var offset = 0
  while offset < q.size {
    let status, count = fs.write s f.file offset draft.bytes[offset..q.size]
    if status != fs.Ok || count <= 0 then return refused status
    offset = offset + count
  }
  let done = fs.close s f.file fs.SYNC (std.session.request ())
  if done.status == fs.Missing then return std.gateway.FILES_CLOSED
  if done.status != fs.Ok then return refused done.status
  let _ = send events Event { project = project, kind = Piece, token = done.info.revision, size = q.size }
  q.size
}
