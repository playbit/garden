-- Read a selected project from a filesystem session and write a plan to
-- an editable one. A session over one generation, as std.fs.snapshot
-- gives, makes a reading consistent. The caller chooses the revisions.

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
global stopped buffer byte

const FILES int = 1085
const PATHS int = 1024
const BYTES int = 16777216

fn stop at_ int, status std.fs.Status -> std.fs.Status = {
  trim stopped
  if at_ >= 0 then {
    let e = entries[at_]
    put (ref stopped) names[e.start..e.end]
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

fn saved s ref std.fs.Session, path str, expected std.fs.Token, bytes str -> std.fs.Status = {
  use std.fs
  let mode = if fs.same expected (fs.any ()) then fs.WRITE + fs.EXCLUSIVE else fs.WRITE
  let file = fs.open s path mode expected
  if file.status != fs.Ok then return file.status
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos < fs.CHUNK then bytes.len else pos + fs.CHUNK
    let status, n = fs.write s file.file pos bytes[pos..end]
    if status != fs.Ok || n != end - pos then {
      let _ = fs.close s file.file fs.DISCARD ({ })
      return if status == fs.Ok then fs.Damaged else status
    }
    pos = end
  }
  (fs.close s file.file fs.SYNC (request ())).status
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
  put (ref stopped) path
  status
}

-- Make a candidate hold a planned set. It is a fork of the target, so an
-- icon it lacks is the source's. Each save replaces only what this
-- reading saw, so a later edit stops it. Writing the same plan again
-- finishes one that was interrupted.
fn write s ref std.fs.Session, plan str, source ref std.fs.Session -> std.fs.Status = {
  use std.fs
  var held = buffer byte
  let status = read s false (ref held)
  if status != fs.Ok then return status
  var pos = 0
  while pos < plan.len {
    let f = try file plan pos
    pos = f.next
    let path = plan[f.path.start..f.path.end]
    let bytes = plan[f.bytes.start..f.bytes.end]
    if let have = find held path then {
      if same held[have.bytes.start..have.bytes.end] bytes then continue
    }
    let made = put_file s path bytes source
    if made != fs.Ok then return refuse path made
  }
  pos = 0
  while pos < held.len {
    let f = try file held pos
    pos = f.next
    let path = held[f.path.start..f.path.end]
    if let _ = find plan path then continue
    let old = fs.open s path fs.READ (fs.any ())
    if old.status != fs.Ok then return refuse path old.status
    let gone = fs.delete s old.file (request ())
    let _ = fs.close s old.file 0 { }
    if gone.status != fs.Ok then return refuse path gone.status
  }
  fs.Ok
}

fn put_file s ref std.fs.Session, path str, bytes str, source ref std.fs.Session -> std.fs.Status = {
  use std.fs
  let old = fs.open s path fs.READ (fs.any ())
  if old.status != fs.Ok && old.status != fs.Missing then return old.status
  let expected = if old.status == fs.Ok then old.info.revision else fs.any ()
  if old.status == fs.Ok then { let _ = fs.close s old.file 0 { } }
  var out = buffer byte
  if text path then add (ref out) path bytes else {
    let found = alone source path (ref out)
    if found != fs.Ok then return found
    if !holds out bytes then return fs.Stale
  }
  let f = try file out 0
  saved s path expected out[f.bytes.start..f.bytes.end]
}

fn holds icon str, id str -> bool = {
  let f = try file icon 0
  same (sha256 icon[f.bytes.start..f.bytes.end]) id
}
