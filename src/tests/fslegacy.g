-- Seed the init-granted archive with one publication in the original wire
-- layout. Only its filesystem ID varies with the disposable disk.
fn main = {
  let admin, boot = endpoint sys.fs.Mount
  var m = try recv boot
  if let archive = m.archive then {
    assert recordmount archive == 0
  } else panic "missing fixture archive"
  assert sys.fs.blobs.begin 3 == sys.fs.blobs.Ok
  assert sys.fs.blobs.append "abc" == sys.fs.blobs.Ok
  let sealed = sys.fs.blobs.seal 1 2
  assert sealed.status == sys.fs.blobs.Ok
  var wire = arr 174 byte
  store wire 0 (load u64 "GRDNFIL1" 0)
  store wire 8 (u64 17)
  store wire 16 (u64 42)
  store wire 24 m.filesystem
  store wire 40 (int 313)
  store wire 48 (u64 11)
  store wire 56 (u64 12)
  store wire 64 (u64 1)
  store wire 72 sealed.pin.id
  store wire 104 sealed.pin.descriptor
  for i in 0..6 { wire[168 + i] = "legacy"[i] }
  var key = arr 16 byte
  store key 0 (load u64 "GRDNFIL1" 0)
  store key 8 (u64 1)
  assert recordstage wire.len == 0
  assert recordwrite 0 wire == 0
  assert recordfinish (sha256 key) > 0
  sys.fs.run m std.fs.Ok
}
