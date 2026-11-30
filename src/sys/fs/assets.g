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
  var value = arr 8 byte
  let existing = recordread k 0 value
  if existing != -66 then {
    if existing < 0 then return status (blobs.failure existing)
    if existing != value.len || !blobs.same value "GRDNAPN1" then return std.fs.Damaged
    return std.fs.Ok
  }
  let staged = recordstage 8
  if staged < 0 then return status (blobs.failure staged)
  let written = recordwrite 0 "GRDNAPN1"
  if written < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure written)
  }
  let finished = recordfinish k
  if finished < 0 then return status (blobs.failure finished)
  std.fs.Ok
}

fn mappin grant int, q ref std.fs.Request -> std.fs.Reply = {
  use std.fs
  if q.offset < 1 || !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.Missing }
  let blob = try decode fs.Digest q.data[0..32]
  let k = pinkey grant q.offset blob
  var value = arr 8 byte
  let found = recordread k 0 value
  if found == -66 then return fs.Reply { status = fs.Missing }
  if found < 0 then return fs.Reply { status = status (blobs.failure found) }
  if found != value.len || !blobs.same value "GRDNAPN1" then return fs.Reply { status = fs.Damaged }
  let p = blobs.pin blob
  if p.status != blobs.Ok then return fs.Reply { status = status p.status }
  mapped fs.FileInfo { filesystem = filesystem, file = q.offset, blob = blob, descriptor = p.pin.descriptor }
}
