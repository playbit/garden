-- Read a selected project from a filesystem session and write a plan to
-- an editable one. A session on one revision, as std.fs.exact gives, makes
-- a reading consistent. The caller chooses the revisions.

type Entry = rec
  file int,
  start int,
  end int,
  body bool

-- Every entry of the last walk and its path, and the bodies by path.
global entries buffer Entry

global names buffer byte
global order buffer int

-- The path at which the last call stopped, empty when it did not.
global stopped buffer PATHS byte

const FILES int = 1085
const PATHS int = 1024
const BYTES int = 16777216

fn say path str = { for i in 0..path.len { if i < PATHS then push stopped path[i] } }

fn stop at_ int, status std.fs.Status -> std.fs.Status = {
  trim stopped
  if at_ >= 0 then {
    let e = entries[at_]
    say names[e.start..e.end]
  }
  status
}

-- Record one listed entry under its parent's path.
-- An alias names a file by its place in one filesystem. A definition
-- needs the bytes, so an alias in a project is refused by name.
-- Keep whole paths in order, which a folder's own order does not give.
fn enter parent int, row ref std.fs.Reply -> std.fs.Status = {
  use std.fs
  let start = names.len
  if parent >= 0 then {
    let p = entries[parent]
    for i in p.start..p.end { push names names[i] }
    push names 47
  }
  put (ref names) row.data[0..row.count]
  let body = fs.hasblob row.info
  push entries Entry { row.info.file, start, names.len, body }
  let n = entries.len - 1
  if names.len - start > PATHS then return stop n fs.Invalid
  if let _ = row.info.alias then return stop n fs.Invalid
  if !body then return fs.Ok
  if order.len == FILES then return stop n fs.Full
  push order n
  var i = order.len - 1
  while i > 0 {
    let e = entries[order[i - 1]]
    if before names[e.start..e.end] names[start..names.len] then break
    order[i] = order[i - 1]
    i = i - 1
  }
  order[i] = n
  fs.Ok
}

fn folder s ref std.fs.Session, parent int, token std.fs.Token -> std.fs.Status = {
  use std.fs
  let list = fs.list s token
  if list.status != fs.Ok then return stop parent list.status
  var status = fs.Ok
  while status == fs.Ok {
    var row = fs.next s list.file
    if row.status == fs.End then break
    if row.status != fs.Ok then status = stop parent row.status else {
      status = enter parent (ref row)
      let closed = fs.close s row.file 0 { }
      if status == fs.Ok then status = closed.status
    }
  }
  let _ = fs.close s list.file 0 { }
  status
}

-- G copies a function that waits into each place that calls it. Each one
-- here has a single caller, which keeps them small in Home.
fn walk s ref std.fs.Session -> std.fs.Status = {
  use std.fs
  trim entries
  trim names
  trim order
  trim stopped
  for i in -1..FILES * 64 {
    if i >= entries.len then return fs.Ok
    var held = fs.Result { file = fs.any () }
    if i >= 0 then held = fs.lookup s entries[i].file
    if held.status != fs.Ok then return stop i held.status
    let status = folder s i held.file
    if i >= 0 then { let _ = fs.close s held.file 0 { } }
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

-- Add one file. Two unmerged versions have no single text, so a person
-- resolves that file before the project can be compared.
fn body s ref std.fs.Session, i int, whole bool, out ref buffer byte -> std.fs.Status = {
  use std.fs
  let e = entries[i]
  let held = fs.lookup s e.file
  if held.status != fs.Ok then return stop i held.status
  let second, _ = fs.head s held.file 1
  var status = if second == fs.End then fs.Ok else if second == fs.Ok then fs.Conflict else second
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
  use std.fs
  word out path.len
  word out size
  put out path
  var bytes = arr fs.CHUNK byte
  var pos = 0
  while pos < size {
    let status, n = fs.read s file pos bytes
    if status != fs.Ok then return status
    if n <= 0 || n > size - pos then return fs.Damaged
    put out bytes[0..n]
    pos = pos + n
  }
  pad out
  fs.Ok
}

-- Append a project's files to a set. A review needs the identity of an
-- icon. Whole gives the bytes, as a build does.
fn read s ref std.fs.Session, whole bool, out ref buffer byte -> std.fs.Status = {
  var status = walk s
  for n in 0..order.len {
    if status != std.fs.Ok then break
    status = body s order[n] whole out
  }
  status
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

-- Make a candidate hold a planned set. It starts from the target and the
-- source together, so a file that only one side changed is there already
-- and one that both changed has two versions until it is saved. A save
-- that is neither side's and not the plan's is a person's. That file
-- stays, and stops the plan with Conflict where it has another version
-- too. Writing the same plan again finishes one that was interrupted.
--
-- A name that neither has is a person's, as after a rename, and so is
-- removing one. Two files that the sides gave one name are the exception:
-- the plan has one of them, and the other goes.
--
-- Files go last to first, so a file's own children go before it. Occupied
-- means that one stays, and deleting its parent would take it along.
fn write s ref std.fs.Session, plan str, target ref std.fs.Session, source ref std.fs.Session, joined bool -> std.fs.Status = {
  use std.fs
  let status = walk s
  if status != fs.Ok then return status
  var pos = 0
  var n = 0
  var twins = buffer int
  loop {
    var path = buffer byte
    var id = 0
    var want = Span { }
    if pos < plan.len then {
      let f = try file plan pos
      pos = f.next
      put (ref path) plan[f.path.start..f.path.end]
      want = f.bytes
      want.present = true
      for i in order {
        if same names[entries[i].start..entries[i].end] path then id = entries[i].file
      }
    } else if n < order.len then {
      n = n + 1
      let e = entries[order[order.len - n]]
      put (ref path) names[e.start..e.end]
      if let _ = find plan path then continue
      id = e.file
    } else break
    var have = Mark { status = fs.Missing }
    var hash = arr 32 byte
    if want.present then hash = if text path then sha256 plan[want.start..want.end] else try decode arr 32 byte plan[want.start..want.end]
    let ours = named target path
    let theirs = if joined then named source path else 0
    var known = ours != 0 || theirs != 0
    if want.present then {
      if id != 0 then {
        if ours != 0 && ours != id then push twins ours
        if theirs != 0 && theirs != id then push twins theirs
      }
    } else for i in twins {
      if i == id then known = true
    }
    if known == (id == 0) then continue
    if id != 0 then {
      have = mark s id
      if have.status != fs.Ok then return refuse path have.status
      if want.present && have.count == 1 && same have.saves[0].id hash then continue
      var a = mark target id
      var b = mark source id
      var person = false
      for i in 0..have.count {
        let save = have.saves[i]
        if !has (ref a) save.at_ && !has (ref b) save.at_ && !(want.present && same save.id hash) then person = true
      }
      if person && have.count > 1 then return refuse path fs.Conflict
      if person then continue
    }
    var made = fs.Ok
    if want.present then made = placed s path have.info.revision plan[want.start..want.end] target source else {
      let old = fs.lookup s id
      made = old.status
      if made == fs.Ok then {
        made = childless s old.file
        if made == fs.Ok then made = (fs.delete s old.file (request ())).status
        let _ = fs.close s old.file 0 { }
      }
    }
    if made != fs.Ok then return refuse path made
  }
  fs.Ok
}

fn childless s ref std.fs.Session, file std.fs.Token -> std.fs.Status = {
  use std.fs
  let list = fs.list s file
  if list.status != fs.Ok then return list.status
  let row = fs.next s list.file
  if row.status == fs.Ok then { let _ = fs.close s row.file 0 { } }
  let _ = fs.close s list.file 0 { }
  if row.status == fs.End then fs.Ok else if row.status == fs.Ok then fs.Occupied else row.status
}

-- A plan has a G file's bytes, and only the identity of any other.
fn placed s ref std.fs.Session, path str, expected std.fs.Token, bytes str, target ref std.fs.Session, source ref std.fs.Session -> std.fs.Status = {
  var out = buffer byte
  if text path then add (ref out) path bytes else {
    var found = alone source path (ref out)
    if found != std.fs.Ok || !icon out bytes then {
      trim out
      found = alone target path (ref out)
    }
    if found != std.fs.Ok then return found
    if !icon out bytes then return std.fs.Stale
  }
  let f = try file out 0
  (saved s path expected out[f.bytes.start..f.bytes.end]).status
}

fn icon set str, id str -> bool = {
  let f = try file set 0
  same (sha256 set[f.bytes.start..f.bytes.end]) id
}
