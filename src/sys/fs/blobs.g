-- The record layer keeps checkpointed extents private until seal. Both
-- local layouts expose the same v1 descriptor followed by the raw bytes.
type Status = enum u32 Ok#0 | Unavailable#1 | Integrity#2 | Bounds#3 | Full#4 | Busy#5 | Io#6

type Pin = rec id std.fs.Digest, descriptor std.fs.BlobInfo
type Result = rec status Status, pin Pin
type Stage = rec active bool, length int, written int

const HEADER int = 64
const CAPACITY int = 68719476736 + HEADER
const CHUNK int = 65536
const EXTENT int = 16777216
const STREAM int = 16

global stage Stage

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- Snapshot maps report an unreadable block as SYS_E_IO. Mapping verifies
-- each block in the supervisor before a byte reaches this cell.
fn failure code int -> Status = if code == -5 || code == -67 then Full else if code == -66 then Unavailable else if code == -68 || code == -7 then Busy else Integrity

fn verify key str, id std.fs.Digest -> Result = {
  var d = arr 64 byte
  let extent = recordread key 0 d
  if extent < 0 then return Result { status = failure extent }
  if !same id (sha256 d) || !same d[0..8] "GRDNBLB1" then return Result { status = Integrity }
  let size = load int d 8
  if size != extent - HEADER then return Result { status = Integrity }
  let code, digest = recordhash key HEADER size
  if code < 0 then return Result { status = failure code }
  if !same d[32..64] digest then return Result { status = Integrity }
  Result { status = Ok, pin = Pin { id, d } }
}

fn pin id std.fs.Digest -> Result = verify id id

fn begin length int -> Status = {
  if stage.active then return Busy
  if length < 0 then return Bounds
  if length > CAPACITY - HEADER then return Full
  let code = if length + HEADER <= EXTENT then recordstage (length + HEADER) else recordadopt STREAM (length + HEADER)
  if code < 0 then return failure code
  stage = Stage { active = true, length = length }
  Ok
}

-- Transfer a filesystem writer's checkpointed edit to the seal operation.
fn adopt slot int, length int -> Status = {
  if stage.active then return Busy
  if length < 0 || length > CAPACITY - HEADER then return Bounds
  let code = recordadopt slot (HEADER + length)
  if code < 0 then return failure code
  stage = Stage { true, length, length }
  Ok
}

fn append bytes str -> Status = {
  if !stage.active || bytes.len > CHUNK || bytes.len > stage.length - stage.written then return Bounds
  let code = recordwrite (HEADER + stage.written) bytes
  if code < 0 then return failure code
  stage.written = stage.written + bytes.len
  Ok
}

-- Report the retirement of the selected stage. A failed retirement stays
-- in its directory slot for another discard by slot, reuse, or recovery.
fn discard -> Status = {
  if !stage.active then return Bounds
  let code = recordfinish ""
  stage = Stage { }
  if code < 0 then failure code else Ok
}

fn seal created int, modified int -> Result = finish created modified true

-- Hash the private stage's stored payload, then write and verify its
-- disjoint descriptor prefix before publishing.
fn finish created int, modified int, sync bool -> Result = {
  if !stage.active || stage.written != stage.length then return Result { status = Bounds }
  let code, payload = recordhash "" HEADER stage.length
  if code < 0 then {
    discard ()
    return Result { status = failure code }
  }
  let d = std.fs.blobinfo stage.length created modified payload
  let id = sha256 d
  let old = pin id
  if old.status != Unavailable then {
    let dropped = discard ()
    if dropped != Ok then return Result { status = dropped }
    return old
  }
  let write = recordwrite 0 d
  if write < 0 then {
    discard ()
    return Result { status = failure write }
  }
  var stored = arr 64 byte
  let extent = recordread "" 0 stored
  if extent != HEADER + stage.length || !same stored d then {
    discard ()
    return Result { status = (if extent < 0 then failure extent else Integrity) }
  }
  let committed = if sync then recordfinish id else recordpublish id
  stage = Stage { }
  if committed == -4 then return Result { status = Io }
  if committed < 0 then return Result { status = failure committed }
  Result { status = Ok, pin = Pin { id, d } }
}

fn read pinned ref Pin, offset int, dest view byte -> Status = {
  let size = load int pinned.descriptor 8
  if size < 0 || size > CAPACITY - HEADER then return Integrity
  if offset < 0 || offset > size || dest.len > CHUNK || dest.len > size - offset then return Bounds
  let code = recordread pinned.id (HEADER + offset) dest
  if code < 0 then return failure code
  Ok
}
