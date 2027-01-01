-- Read a selected project from a filesystem session and write a plan to
-- an editable one. A session on one revision, as std.fs.exact gives, makes
-- a reading consistent. The caller chooses the revisions.

type Entry = rec
  file int,
  start int,
  end int,
  body bool,
  alias bool,
  revision std.fs.Token,
  blob std.fs.Digest,
  digest std.fs.Digest,
  size int

-- Every entry of the last walk and its path, and the bodies by path.
global entries buffer Entry

global names buffer byte
global order buffer int

-- The path at which the last call stopped, empty when it did not.
global stopped buffer PATHS byte

-- The folder that the last walk began at, with a slash, or nothing.
global above buffer PATHS byte

-- All that a project can keep.
const MOST int = 16384
const PATHS int = 1024

-- The files go to Source, which takes this much: SOURCE_IMPORT_MAX in
-- lang/mirror_format.h.
const BYTES int = 20 * 1024 * 1024

fn say path str = { for c in path { if stopped.len < PATHS then push stopped c } }

fn stop at_ int, status std.fs.Status -> std.fs.Status = {
  trim stopped
  if at_ >= 0 then {
    let e = entries[at_]
    say above
    say names[e.start..e.end]
  }
  status
}

-- What a walk is for. Comparing takes every file, so it stops at one that
-- people saved apart with different bytes, which has no single text. Writing
-- takes every file as it is. Building can pass over what it does not need.
type Walk = enum#byte Comparing#0 | Writing#1 | Building#2

-- Record one listed entry under its parent's path.
-- An alias names a file by its place in one filesystem. A definition
-- needs the bytes, so an alias is refused by name where it is needed.
-- Keep whole paths in order, which a folder's own order does not give.
fn enter parent int, row ref std.fs.Reply, why Walk -> std.fs.Status = {
  use std.fs
  let start = names.len
  if parent >= 0 then {
    let p = entries[parent]
    for i in p.start..p.end { push names names[i] }
    push names 47
  }
  put (ref names) row.data[0..row.count]
  let body = fs.hasblob row.info
  let alias = if let _ = row.info.alias then true else false
  push entries Entry { row.info.file, start, names.len, body, alias, row.info.revision, row.info.blob, identity row.info, load int row.info.descriptor 8 }
  let n = entries.len - 1
  if names.len - start > PATHS then return stop n fs.Invalid
  if alias && why != Building then return stop n fs.Invalid
  if !body && !alias then return fs.Ok
  if order.len == MOST then return stop n fs.Full
  let place = reach names[start..names.len]
  push order n
  var i = order.len - 1
  while i > place {
    order[i] = order[i - 1]
    i = i - 1
  }
  order[i] = n
  fs.Ok
}

-- Where a path is in the order, or would be.
fn reach wanted str -> int = {
  var low = 0
  var high = order.len
  while low < high {
    let middle = (low + high) / 2
    if before (path order[middle]) wanted then low = middle + 1 else high = middle
  }
  low
}

-- The entry that has a path, or -1.
fn listed wanted str -> int = {
  let i = reach wanted
  if i < order.len && same (path order[i]) wanted then order[i] else -1
}

-- The entry of a set of sys.review that has this file as it is here, or -1.
-- A revision of a file names all that people saved in it, so nothing of it
-- needs to be read again.
fn held n int -> int = {
  for side in 0..4 {
    let i = seek side (path n)
    if i >= 0 && sys.review.entries[i].file == entries[n].file && std.fs.same sys.review.entries[i].revision entries[n].revision then return i
  }
  -1
}

fn folder s ref std.fs.Session, parent int, token std.fs.Token, why Walk -> std.fs.Status = {
  use std.fs
  let list = fs.list s token
  if list.status != fs.Ok then return stop parent list.status
  var status = fs.Ok
  while status == fs.Ok {
    var row = fs.next s list.file
    if row.status == fs.End then break
    if row.status != fs.Ok then status = stop parent row.status else {
      status = enter parent (ref row) why
      let n = entries.len - 1
      var version = if status == fs.Ok && why == Comparing && entries[n].body && held n < 0 then 0 else -1
      while version >= 0 {
        let more, h = fs.head s row.file version
        if more == fs.End then break
        status = if more != fs.Ok then stop n more else if same h.descriptor[32..64] entries[n].digest then fs.Ok else stop n fs.Conflict
        version = if status == fs.Ok then version + 1 else -1
      }
      let closed = fs.close s row.file 0 { }
      if status == fs.Ok then status = closed.status
    }
  }
  let _ = fs.close s list.file 0 { }
  status
}

-- G copies a function that waits into each place that calls it. Each one
-- here has a single caller in each program, which keeps them small in Home.
-- Paths begin under top, a folder, or nothing for the whole project.
fn walk s ref std.fs.Session, top str, why Walk -> std.fs.Status = {
  use std.fs
  trim above
  if top.len > 0 then {
    for c in top { push above c }
    push above 47
  }
  trim entries
  trim names
  trim order
  trim stopped
  for i in -1..MOST {
    if i >= entries.len then return fs.Ok
    if i >= 0 && entries[i].alias then continue
    var held = fs.Result { file = fs.any () }
    if i >= 0 then held = fs.lookup s entries[i].file else if top.len > 0 then held = fs.open s top fs.READ (fs.any ())
    if held.status != fs.Ok then return stop i held.status
    let status = folder s i held.file why
    if !fs.same held.file (fs.any ()) then { let _ = fs.close s held.file 0 { } }
    if status != fs.Ok then return status
  }
  stop (-1) fs.Full
}

-- A descriptor holds the digest of the bytes alone. The body's own ID
-- also covers its times, which two copies of one icon need not share.
fn identity info std.fs.FileInfo -> std.fs.Digest = {
  var id = arr 32 byte
  std.blit id info.descriptor[32..64]
  id
}

-- Add one file to a build. Unmerged versions with different bytes have no single text,
-- so a person resolves that file before the project can be compared.
fn body s ref std.fs.Session, i int, whole bool, out ref buffer byte -> std.fs.Status = {
  use std.fs
  let e = entries[i]
  if e.alias then return stop i fs.Invalid
  let held = fs.lookup s e.file
  if held.status != fs.Ok then return stop i held.status
  var status = fs.Ok
  var other = 0
  while status == fs.Ok {
    let more, h = fs.head s held.file other
    if more == fs.End then break
    status = if more != fs.Ok then more else if same h.descriptor[32..64] (identity held.info) then fs.Ok else fs.Conflict
    other = other + 1
  }
  if status == fs.Ok then {
    if !whole && !text names[e.start..e.end] then {
      add out names[e.start..e.end] (identity held.info)
    } else {
      let size = load int held.info.descriptor 8
      if size < 0 || size > BYTES - out.len then status = fs.Full else {
        var path = buffer byte
        put (ref path) names[e.start..e.end]
        status = copied s held.file path size out
      }
    }
  }
  let _ = fs.close s held.file 0 { }
  if status == fs.Ok then fs.Ok else stop i status
}

fn copied s ref std.fs.Session, file std.fs.Token, path str, size int, out ref buffer byte -> std.fs.Status = {
  word out path.len
  word out size
  put out path
  let status = poured s file size out
  pad out
  status
}

fn poured s ref std.fs.Session, file std.fs.Token, size int, out ref buffer byte -> std.fs.Status = {
  use std.fs
  let start = out.len
  var pos = 0
  while pos < size {
    var window = fs.maprange s file pos fs.WINDOW
    if window.status != fs.Ok then return window.status
    if window.count <= 0 || window.count > size - pos then return fs.Damaged
    if let memory = window.memory then if let bytes = map memory then put out bytes[0..window.count]
    pos = pos + window.count
    if out.len != start + pos then return fs.Full
  }
  fs.Ok
}

-- Read a whole project as one set of sys.review. A file that another set has
-- too is listed and not read again. Any other is read if Source takes it, and
-- has only its identity otherwise.
fn read s ref std.fs.Session, side int -> std.fs.Status = {
  use std.fs
  release side
  let status = walk s "" Comparing
  if status != fs.Ok then return status
  let start = sys.review.entries.len
  var size = 0
  for n in order {
    let e = entries[n]
    let source = compiles (path n)
    if source then size = size + 16 + (path n).len + e.size
    if e.size < 0 || size > BYTES then return stop n fs.Full
    let known = held n
    if known >= 0 then {
      let one = sys.review.entries[known]
      push sys.review.entries one
      continue
    }
    var bytes = buffer byte
    if source then {
      let file = fs.lookup s e.file
      let got = if file.status == fs.Ok then poured s file.file e.size (ref bytes) else file.status
      if file.status == fs.Ok then { let _ = fs.close s file.file 0 { } }
      if got != fs.Ok then return stop n got
    } else put (ref bytes) e.digest
    push sys.review.entries sys.review.Entry { piece (ref revisions) (path n), piece (ref revisions) bytes, e.file, e.revision, e.blob }
  }
  sets[side] = Span { true, start, sys.review.entries.len }
  fs.Ok
}

-- Where a project keeps its G source. Its bindings are there, in src or
-- else beside everything else.
fn root s ref std.fs.Session -> buffer 8 byte = {
  use std.fs
  var top = buffer 8 byte
  let held = fs.open s "src/bindings" fs.READ (fs.any ())
  if held.status == fs.Ok then {
    if fs.hasblob held.info then for c in "src" { push top c }
    let _ = fs.close s held.file 0 { }
  }
  top
}

-- Append what a build of the project's programs needs: its G files, and each
-- other file that a constant in one of them names. The paths begin under the
-- G source. Nothing else in the project can stop a build.
fn inputs s ref std.fs.Session, whole bool, out ref buffer byte -> std.fs.Status = {
  use std.fs
  let top = root s
  var status = walk s top Building
  var source = buffer byte
  for n in order {
    if status != fs.Ok then break
    if text (path n) then status = body s n true (ref source)
  }
  let texts = quoted source
  var pos = 0
  for n in order {
    if status != fs.Ok then break
    if text (path n) then {
      let f = try file source pos
      put out source[pos..f.next]
      pos = f.next
    } else {
      var used = mentioned source texts (path n)
      if !used && !entries[n].alias then {
        let held = fs.lookup s entries[n].file
        if held.status != fs.Ok then return stop n held.status
        let _ = fs.close s held.file 0 { }
        used = identified source texts held.info
      }
      if used then status = body s n whole out
    }
  }
  status
}

fn path n int -> view byte = names[entries[n].start..entries[n].end]

-- Whether a constant has the file's Blob ID.
fn identified source str, texts view Span, info std.fs.FileInfo -> bool = {
  let id = std.base58.encode (sha256 (std.fs.blobinfo (load int info.descriptor 8) 0 0 (identity info)))
  for t in texts { if same source[t.start..t.end] id then return true }
  false
}

-- ---- writing a plan --------------------------------------------------------

-- Each save has a request of its own, so an answer that was lost can be
-- recovered and never applied twice.
global requests std.fs.RequestId

fn request -> std.fs.RequestId = {
  if requests.client == 0 then {
    var bytes = arr 8 byte
    assert randombytes bytes
    requests.client = load u64 bytes 0 | 1
  }
  requests.number = requests.number + 1
  requests
}

fn saved s ref std.fs.Session, path str, expected std.fs.Token, bytes str -> std.fs.Result = {
  use std.fs
  let mode = if fs.same expected (fs.any ()) then fs.WRITE + fs.EXCLUSIVE else fs.WRITE
  let file = fs.open s path mode expected
  if file.status != fs.Ok then return file
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos < fs.CHUNK then bytes.len else pos + fs.CHUNK
    let status, n = fs.write s file.file pos bytes[pos..end]
    if status != fs.Ok || n != end - pos then {
      let _ = fs.close s file.file fs.DISCARD ({ })
      return fs.Result { status = (if status == fs.Ok then fs.Damaged else status) }
    }
    pos = end
  }
  fs.close s file.file fs.SYNC (request ())
}

fn alone s ref std.fs.Session, path str, out ref buffer byte -> std.fs.Status = {
  use std.fs
  let held = fs.open s path fs.READ (fs.any ())
  if held.status != fs.Ok then return held.status
  let size = load int held.info.descriptor 8
  let status = if size < 0 || size > BYTES then fs.Full else copied s held.file path size out
  let _ = fs.close s held.file 0 { }
  status
}

fn refuse path str, status std.fs.Status -> std.fs.Status = {
  trim stopped
  say path
  status
}

-- A file by its ID, which every branch shares, and its unmerged saves with
-- their bytes' digests.
const SAVES int = 4

type Save = rec at_ std.fs.Token, id std.fs.Digest

type Mark = rec
  status std.fs.Status,
  info std.fs.FileInfo,
  count int,
  saves arr SAVES Save

fn mark s ref std.fs.Session, file int -> Mark = {
  use std.fs
  let held = fs.lookup s file
  var m = Mark { status = held.status, info = held.info }
  if held.status != fs.Ok then return m
  loop {
    let status, h = fs.head s held.file m.count
    if status == fs.End then break
    if status == fs.Ok && m.count == SAVES then m.status = fs.Full
    if status != fs.Ok then m.status = status
    if m.status != fs.Ok then break
    m.saves[m.count].at_ = h.assignment
    std.blit m.saves[m.count].id h.descriptor[32..64]
    m.count = m.count + 1
  }
  let _ = fs.close s held.file 0 { }
  m
}

fn has m ref Mark, save std.fs.Token -> bool = {
  if m.status != std.fs.Ok then return false
  for i in 0..m.count { if std.fs.same m.saves[i].at_ save then return true }
  false
}

-- The file that a revision has by a name, or 0.
fn named s ref std.fs.Session, path str -> int = {
  use std.fs
  let held = fs.open s path fs.READ (fs.any ())
  if held.status != fs.Ok then return 0
  let _ = fs.close s held.file 0 { }
  held.info.file
}

-- Make a candidate hold the set of sys.review that was planned for it. It
-- starts from both, the target and the source together, so a file that only one side changed is there
-- already and one that both changed has two versions until it is saved. A
-- save that both lacks and that is not the plan's is a person's. That file
-- stays, and stops the plan with Conflict where it has another version
-- too. Writing the same plan again finishes one that was interrupted.
--
-- A name that has another file than in both, or none, is a person's work,
-- as after a rename. Two files that the sides gave one name have a name
-- each in both. The plan has one of them, and the other goes.
--
-- Files go last to first, so a file's own children go before it. Occupied
-- means that one stays, and deleting its parent would take it along. A
-- file that someone saves or renames during this stops it with Conflict.
fn write s ref std.fs.Session, both ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let status = walk s "" Writing
  if status != fs.Ok then return status
  let plan = sets[CANDIDATE]
  var next = plan.start
  var n = order.len
  loop {
    var path = buffer byte
    var id = 0
    var seen = fs.any ()
    var want = sys.review.Entry { }
    if next < plan.end then {
      want = sys.review.entries[next]
      next = next + 1
      put (ref path) revisions[want.path.start..want.path.end]
      let here = listed path
      if here >= 0 then {
        id = entries[here].file
        if want.file == id && fs.same want.revision entries[here].revision then continue
      }
    } else if n > 0 then {
      n = n - 1
      let e = entries[order[n]]
      put (ref path) names[e.start..e.end]
      if seek CANDIDATE path >= 0 then continue
      id = e.file
      seen = e.revision
    } else break
    if named both path != id then continue
    let wanted = want.bytes.present
    var bytes = buffer byte
    put (ref bytes) revisions[want.bytes.start..want.bytes.end]
    let source = compiles path
    let hash = if source then sha256 bytes else if wanted then try decode arr 32 byte bytes else arr 32 byte
    var have = Mark { status = fs.Missing }
    if id != 0 then {
      have = mark s id
      if have.status != fs.Ok then return refuse path have.status
      if wanted && have.count == 1 && same have.saves[0].id hash then continue
      var known = mark both id
      var person = false
      for i in 0..have.count {
        let save = have.saves[i]
        if !has (ref known) save.at_ && !(wanted && same save.id hash) then person = true
      }
      if person && have.count > 1 then return refuse path fs.Conflict
      if person then continue
    }
    var made = fs.Ok
    if wanted && source then made = (saved s path have.info.revision bytes).status else if wanted then made = placed s root path have.info.revision want.blob else {
      let old = fs.lookup s id
      made = old.status
      if made == fs.Ok then {
        made = (fs.delete_exact s old.file seen (request ())).status
        let _ = fs.close s old.file 0 { }
      }
    }
    if made != fs.Ok then return refuse path made
  }
  fs.Ok
}

-- Save the bytes that the project calls blob. They go from where it keeps
-- them, a window at a time.
fn placed s ref std.fs.Session, root ref std.fs.Root, path str, expected std.fs.Token, blob std.fs.Digest -> std.fs.Status = {
  use std.fs
  let status, grant = fs.pin root blob
  if status != fs.Ok then return status
  var source = try grant
  let mode = if fs.same expected (fs.any ()) then fs.WRITE + fs.EXCLUSIVE else fs.WRITE
  let file = fs.open s path mode expected
  if file.status != fs.Ok then return file.status
  var wrote = fs.Ok
  var pos = 0
  loop {
    var part = fs.maprange (ref source) { } pos fs.WINDOW
    wrote = part.status
    if wrote != fs.Ok || part.count == 0 then break
    let held = part.memory
    if let memory = held then {
      let put, n = fs.writememory s file.file pos memory part.count
      wrote = if put == fs.Ok && n != part.count then fs.Damaged else put
    } else wrote = fs.Damaged
    if wrote != fs.Ok then break
    pos = pos + part.count
  }
  let done = fs.close s file.file (if wrote == fs.Ok then fs.SYNC else fs.DISCARD) (request ())
  if wrote == fs.Ok then done.status else wrote
}
