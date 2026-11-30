-- Bind retention to the actual revision and the granted physical subtree.
-- Only a previously verified read in this grant creates a matching record.
fn pinkey grant int, file int, blob std.fs.Digest -> std.fs.Digest = {
  var key = arr 72 byte
  store key 0 (load u64 "GRDNAPK1" 0)
  store key 8 filesystem
  store key 24 grant
  store key 32 file
  store key 40 blob
  sha256 key
}

fn retain grant int, info std.fs.FileInfo -> std.fs.Status = {
  let checked = blobs.pin info.blob
  if checked.status != blobs.Ok then return status checked.status
  let k = pinkey grant info.file info.blob
  marker k "GRDNAPN1"
}

fn marker k std.fs.Digest, magic str -> std.fs.Status = {
  var value = arr 8 byte
  let existing = recordread k 0 value
  if existing != -66 then {
    if existing < 0 then return status (blobs.failure existing)
    if existing != value.len || !blobs.same value magic then return std.fs.Damaged
    return std.fs.Ok
  }
  let staged = recordstage 8
  if staged < 0 then return status (blobs.failure staged)
  let written = recordwrite 0 magic
  if written < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure written)
  }
  let finished = recordfinish k
  if finished < 0 then return status (blobs.failure finished)
  std.fs.Ok
}

-- A save receipt pins the same grant/file/descriptor while pending
-- and after source takes ownership. Other requests can pin it too.
fn mappin grant int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if q.offset < 1 || !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.Missing }
  let blob = try decode fs.Digest q.data[0..32]
  let k = pinkey grant q.offset blob
  var value = arr 8 byte
  let found = recordread k 0 value
  if found == -66 then {
    var held = false
    for saved in history {
      if saved.savepin && saved.grant == grant && saved.info.file == q.offset && blobs.same saved.info.blob blob then {
        let state = savestate grant saved.request
        if state < 0 then return fs.Reply { status = fs.Damaged }
        if state != RELEASED then {
          held = true
          break
        }
      }
    }
    if !held then return fs.Reply { status = fs.Missing }
  } else {
    if found < 0 then return fs.Reply { status = status (blobs.failure found) }
    if found != value.len || !blobs.same value "GRDNAPN1" then return fs.Reply { status = fs.Damaged }
  }
  let p = blobs.pin blob
  if p.status != blobs.Ok then return fs.Reply { status = status p.status }
  mapped fs.FileInfo { filesystem = filesystem, file = q.offset, blob = blob, descriptor = p.pin.descriptor }
}

-- A published save pins this generation until the grant releases its request.
-- The release marker refers to the receipt, independent of the namespace.
const PENDING int = 0

const COMMITTED int = 1
const RELEASED int = 2

fn releasekey grant int, request std.fs.RequestId -> std.fs.Digest = {
  var key = arr 48 byte
  store key 0 (load u64 "GRDNSRL1" 0)
  store key 8 filesystem
  store key 24 grant
  store key 32 request
  sha256 key
}

fn savestate grant int, request std.fs.RequestId -> int = {
  var value = arr 8 byte
  let found = recordread (releasekey grant request) 0 value
  if found == -66 then return PENDING
  if found != 8 then return -1
  if blobs.same value "GRDNSRL1" then return RELEASED
  if blobs.same value "GRDNSCP1" then return COMMITTED
  -1
}

fn savedpin saved ref Saved, op int -> std.fs.Reply = {
  use std.fs
  if !saved.savepin then return fs.Reply { status = fs.Missing }
  if op == fs.COMPLETE_SAVE then return fs.Reply { status = marker (releasekey saved.grant saved.request) "GRDNSCP1" }
  let state = savestate saved.grant saved.request
  if state < 0 then return fs.Reply { status = fs.Damaged }
  if state != PENDING then return fs.Reply { status = fs.Missing }
  let verified = blobs.pin saved.info.blob
  if verified.status != blobs.Ok then return fs.Reply { status = status verified.status }
  if !blobs.same verified.pin.descriptor saved.info.descriptor then return fs.Reply { status = fs.Damaged }
  fs.Reply { info = saved.info }
}
