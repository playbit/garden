-- The record layer keeps checkpointed extents private until seal. Both
-- local layouts expose the same v1 descriptor followed by the raw bytes.
type Status = enum#u32 Ok#0 | Unavailable#1 | Integrity#2 | Bounds#3 | Full#4 | Busy#5 | Io#6

type Pin = rec id std.fs.Digest, descriptor std.fs.BlobInfo, cached bool
type Preparation = rec pin opt Pin, retained bool
type Result = rec status Status, pin Pin
type Stage = rec active bool, length int, written int

const HEADER int = 64
const CAPACITY int = (2048 * (2097152 / 16) - 5) * EXTENT + HEADER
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
-- each block in Bedrock before a byte reaches this cell.
fn failure code int -> Status = if code == -5 || code == -67 then Full else if code == -66 then Unavailable else if code == -68 || code == -7 then Busy else Integrity

fn descriptor key str, id std.fs.Digest -> Result = {
  if project && same key id then {
    let i = compact.find id
    if i >= 0 then return Result { Ok, compact.pinof i }
  }
  recorddescriptor key id
}

fn recorddescriptor key str, id std.fs.Digest -> Result = {
  var d = arr 64 byte
  let extent = recordread key 0 d
  if extent < 0 then return Result { status = failure extent }
  if !same id (sha256 d) || !same d[0..8] "GRDNBLB1" then return Result { status = Integrity }
  if load int d 8 != extent - HEADER then return Result { status = Integrity }
  Result { Ok, Pin { id, d, false } }
}

fn verify key str, id std.fs.Digest -> Result = {
  if project && same key id then {
    let i = compact.find id
    if i >= 0 then return Result { Ok, compact.pinof i }
  }
  verifyrecord key id
}

fn verifyrecord key str, id std.fs.Digest -> Result = {
  let r = recorddescriptor key id
  if r.status != Ok then return r
  let code, sum = recordhash key HEADER (load int r.pin.descriptor 8)
  if code < 0 then return Result { status = failure code }
  if !same r.pin.descriptor[32..64] sum then return Result { status = Integrity }
  r
}

-- File publications, their recovery journal and private ciphertext own canonical
-- records. A separately owned cache record can be retired without taking a
-- file or another descriptor's extent. The on-wire descriptor stays identical.
fn cachekey id std.fs.Digest -> std.fs.Digest = {
  var key = arr 40 byte
  store key 0 (load u64 "GRDNCAC1" 0)
  store key 8 id
  sha256 key
}

fn storage p Pin -> std.fs.Digest = if p.cached then cachekey p.id else p.id
fn pin id std.fs.Digest -> Result = verify id id

fn openlive id std.fs.Digest, live (fn -> bool) -> Result = {
  let i = compact.find id
  if i >= 0 then return if live () then Result { Ok, compact.pinof i } else Result { status = Busy }
  let r = recorddescriptor id id
  if r.status != Ok then return r
  let checked, sum = digest (-1) id (load int r.pin.descriptor 8) { live () }
  if checked != Ok then return Result { status = checked }
  if !same r.pin.descriptor[32..64] sum then return Result { status = Integrity }
  r
}

-- While a session seals its own draft other sessions may publish through
-- the shared stage. Only immutable keys or this writer's slot cross a yield.
fn digest slot int, key str, size int, live (fn -> bool) -> Status, std.fs.Digest = {
  var state = arr 40 byte
  loop {
    if !live () then return Busy, arr 32 byte
    let done = cache.hashstep slot key HEADER size state
    if done < 0 then return failure done, arr 32 byte
    if done == size then {
      var sum = arr 32 byte
      std.blit sum state[0..32]
      return Ok, sum
    }
    yield ()
  }
}

-- Return the candidate ID and whether a previously retained copy verifies.
fn prepare slot int, size int, created int, modified int, phase ref HashState -> Result, bool = preparedraft slot size created modified {
  copy phase != Retired
}

fn preparedraft slot int, size int, created int, modified int, live (fn -> bool) -> Result, bool = preparestored slot size created modified false {
  live ()
}

-- Verification yields between blocks. A pressure write may retire this
-- cache copy while the complete, independently hashed draft is still ours.
fn preparestored slot int, size int, created int, modified int, cached bool, live (fn -> bool) -> Result, bool = {
  let checked, sum = digest slot "" size { live () }
  if checked != Ok then return Result { status = checked }, false
  let d = std.fs.blobinfo size created modified sum
  var p = Pin { sha256 d, d, cached }
  if cached then {
    let canonical = shared.legacy p.id
    if canonical.status == Ok then p.cached = false else if canonical.status != Unavailable then return canonical, false
  }
  let key = storage p
  var stored = arr 64 byte
  let extent = recordread key 0 stored
  if extent < 0 then {
    let err = failure extent
    if err == Unavailable then return Result { Ok, p }, false
    return Result { status = err }, false
  }
  if extent != HEADER + size || !same stored d then return Result { status = Integrity }, false
  let verified, retained = digest (-1) key size { live () }
  if cached && verified == Unavailable then return Result { Ok, p }, false
  if verified != Ok then return Result { status = verified }, false
  if !same retained sum then return Result { status = Integrity }, false
  Result { Ok, p }, true
}

fn begin length int -> Status = {
  if stage.active then return Busy
  if length < 0 then return Bounds
  if length > CAPACITY - HEADER then return Full
  let code = if length + HEADER <= EXTENT then cache.stage (length + HEADER) else cache.adopt STREAM (length + HEADER)
  if code < 0 then return failure code
  stage = Stage { active = true, length = length }
  Ok
}

-- Transfer a filesystem writer's checkpointed edit to the seal operation.
fn adopt slot int, length int -> Status = {
  if stage.active then return Busy
  if length < 0 || length > CAPACITY - HEADER then return Bounds
  let code = cache.adopt slot (HEADER + length)
  if code < 0 then return failure code
  stage = Stage { true, length, length }
  Ok
}

fn append bytes str -> Status = {
  if !stage.active || bytes.len > CHUNK || bytes.len > stage.length - stage.written then return Bounds
  let code = cache.write (HEADER + stage.written) bytes
  if code < 0 then return failure code
  stage.written = stage.written + bytes.len
  Ok
}

-- Report the retirement of the selected stage. A failed retirement stays
-- in its directory slot for another discard by slot, reuse, or recovery.
fn discard -> Status = discardstage true

fn discardstage sync bool -> Status = {
  if !stage.active then return Bounds
  let code = if sync then recordfinish "" else recordpublish ""
  stage = Stage { }
  if code < 0 then failure code else Ok
}

fn seal created int, modified int -> Result = finish created modified true

-- Hash the private stage's stored payload, then write and verify its
-- disjoint descriptor prefix before publishing.
fn finish created int, modified int, sync bool -> Result = finishchecked created modified sync ""

fn finishchecked created int, modified int, sync bool, expected str -> Result = {
  if !stage.active || stage.written != stage.length then return Result { status = Bounds }
  let code, payload = cache.hashstage HEADER stage.length
  if code < 0 then {
    discardstage sync
    return Result { status = failure code }
  }
  let d = std.fs.blobinfo stage.length created modified payload
  let id = sha256 d
  if expected.len != 0 && !same expected id then {
    discardstage sync
    return Result { status = Integrity }
  }
  let old = pin id
  if old.status != Unavailable then {
    let dropped = discardstage sync
    if dropped != Ok then return Result { status = dropped }
    return old
  }
  install Pin { id, d, false } sync
}

fn install p Pin, sync bool -> Result = {
  let write = cache.write 0 p.descriptor
  if write < 0 then {
    discardstage sync
    return Result { status = failure write }
  }
  var stored = arr 64 byte
  let extent = cache.readstage 0 stored
  if extent != HEADER + stage.length || !same stored p.descriptor then {
    discardstage sync
    return Result { status = (if extent < 0 then failure extent else Integrity) }
  }
  let key = storage p
  let committed = if sync then cache.finish key else cache.publish key
  stage = Stage { }
  if committed == -4 then return Result { status = Io }
  if committed < 0 then return Result { status = failure committed }
  Result { status = Ok, pin = p }
}

fn read pinned ref Pin, offset int, dest view byte -> Status = {
  let size = load int pinned.descriptor 8
  if size < 0 || size > CAPACITY - HEADER then return Integrity
  if offset < 0 || offset > size || dest.len > CHUNK || dest.len > size - offset then return Bounds
  if !pinned.cached && project && size <= compact.LIMIT then {
    let i = compact.find pinned.id
    if i >= 0 then return compact.read i offset dest
  }
  let code = recordread (storage (copy pinned)) (HEADER + offset) dest
  if code < 0 then return failure code
  Ok
}
