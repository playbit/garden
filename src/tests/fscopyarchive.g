-- An incoming copied birth can carry an alias and physical children. This
-- raw v6 record is also the independent offset fixture for the stored layout.
fn main = {
  use sys.fs sys.fs.blobs
  let admin, boot = endpoint fs.Mount
  var m = try recv boot
  if let archive = m.archive then {
    assert recordmount archive == 0
  } else panic "missing fixture archive"
  assert blobs.begin 4 == blobs.Ok && blobs.append "keep" == blobs.Ok
  let sealed = blobs.seal 12 34
  assert sealed.status == blobs.Ok
  var wire = arr 512 byte
  store wire 0 (load u64 "GRDNFIL6" 0)
  store wire 8 (fsclient.id 77)
  store wire 24 m.filesystem
  store wire 40 std.fs.Token { m.epoch, 1 }
  store wire 64 (int 1)
  store wire 72 (int 1)
  store wire 80 (int 2)
  store wire 88 (int 9700)
  store wire 104 (int (-1))
  store wire 112 (int 9700)
  store wire 120 m.filesystem
  store wire 136 (int 1)
  store wire 144 sealed.pin.id
  store wire 176 sealed.pin.descriptor
  store wire 240 (u16 6)
  store wire 242 (u16 4)
  for i in 0..10 { wire[244 + i] = "parentkind"[i] }
  store wire 254 (int 0)
  store wire 262 (int 9701)
  store wire 390 (u16 5)
  for i in 0..5 { wire[394 + i] = "child"[i] }
  if m.first == 9801 then store wire 254 (int 1)
  if m.first == 9802 then store wire 262 (int 9700)
  if m.first == 9803 || m.first == 9804 then {
    let payload = if m.first == 9803 then "" else "keep"
    let descriptor = std.fs.blobinfo payload.len 56 78 (sha256 payload)
    let id = sha256 descriptor
    store wire 294 id
    store wire 326 descriptor
    if m.first == 9804 then {
      assert recordstage 68 == 0 && recordwrite 0 descriptor == 0 && recordwrite 64 "lost" == 0
      assert recordfinish id > 0
    }
    var probe = arr 8 byte
    assert fs.archive.readexact (fs.key 1) 0 probe 399 == std.fs.Unavailable
    assert fs.copywire.replay (fs.key 1) 399 == std.fs.Unavailable
  }
  assert recordstage 399 == 0 && recordwrite 0 wire[0..399] == 0
  assert recordfinish (fs.key 1) > 0
  fs.run m std.fs.Ok
}
