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
fn retained grant int, file int, blob std.fs.Digest -> std.fs.Status = {
  use std.fs
  if tree.access 0 (tree.byid grant) != fs.Ok then return fs.Denied
  let k = pinkey grant file blob
  var value = arr 8 byte
  let found = recordread k 0 value
  if found == -66 then {
    for saved in history {
      if saved.savepin && saved.grant == grant && saved.info.file == file && blobs.same saved.info.blob blob then {
        let state = savestate grant saved.request
        if state < 0 then return fs.Damaged
        if state != RELEASED then return fs.Ok
      }
    }
    return fs.Missing
  }
  if found < 0 then return status (blobs.failure found)
  if found != value.len || !blobs.same value "GRDNAPN1" then return fs.Damaged
  fs.Ok
}

fn mappin owner int, grant int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if q.offset < 1 || !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.Missing }
  let blob = try decode fs.Digest q.data[0..32]
  let held = retained grant q.offset blob
  if held != fs.Ok then return fs.Reply { status = held }
  let checked, pin = sessionpin owner blob
  if checked != fs.Ok then return fs.Reply { status = checked }
  let live = retained grant q.offset blob
  if live != fs.Ok then return fs.Reply { status = live }
  let result = mapbytes owner fs.FileInfo { filesystem = filesystem, file = q.offset, blob = blob, descriptor = pin.descriptor } 0 0
  if result.status == fs.Ok && load int pin.descriptor 8 > fs.WINDOW then {
    let final = retained grant q.offset blob
    if final != fs.Ok then return fs.Reply { status = final }
  }
  result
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

fn savedpin owner int, saved Saved, op int -> std.fs.Reply = {
  use std.fs
  if !saved.savepin then return fs.Reply { status = fs.Missing }
  if op == fs.COMPLETE_SAVE then return fs.Reply { status = marker (releasekey saved.grant saved.request) "GRDNSCP1" }
  let state = savestate saved.grant saved.request
  if state < 0 then return fs.Reply { status = fs.Damaged }
  if state != PENDING then return fs.Reply { status = fs.Missing }
  let verified, pin = sessionpin owner saved.info.blob
  if verified != fs.Ok then return fs.Reply { status = verified }
  if tree.access 0 (tree.byid saved.grant) != fs.Ok then return fs.Reply { status = fs.Denied }
  let live = savestate saved.grant saved.request
  if live < 0 then return fs.Reply { status = fs.Damaged }
  if live != PENDING then return fs.Reply { status = fs.Missing }
  if !blobs.same pin.descriptor saved.info.descriptor then return fs.Reply { status = fs.Damaged }
  fs.Reply { info = saved.info }
}
