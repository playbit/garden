-- Exercise a pinned reader across random writes to a checkpointed edit.
-- Spill a short prefix in another live writer. Read from a hole across
-- its boundary into an allocated extent, and check an earlier overwrite.
fn sparse s ref std.fs.Session = {
  use std.fs sys.fs.blobs
  let f = fsclient.opened s "sparse" fs.WRITE (fs.any ())
  fsclient.put s f 0 "prefix"
  fsclient.put s f (2 * fslarge.EXTENT) "end"
  fsclient.put s f 1 "!"
  fsclient.closeok s f fs.SYNC 3
  let r = fsclient.opened s "sparse" fs.READ (fs.any ())
  var buf = arr 8 byte
  let status, n = fs.read s r (2 * fslarge.EXTENT - 5) buf
  assert status == fs.Ok && n == 8 && blobs.same buf "\0\0\0\0\0end"
  let head, count = fs.read s r 0 buf
  assert head == fs.Ok && count == 8 && blobs.same buf "p!efix\0\0"
  assert (fs.close s r 0 (fsclient.noid ())).status == fs.Ok
}

-- Overwrite two already-checkpointed extents, then restore the pattern.
fn exercise cut bool, exhaust bool = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  let old = fs.open s "body" fs.READ (fs.any ())
  assert old.status == fs.Ok
  let writer = fsclient.opened s "body" fs.WRITE old.info.revision
  let status = fslarge.stream s writer (if exhaust then fslarge.GIB else fsextents.NEW) 29
  if exhaust then {
    assert status == fs.Full
    assert (fs.close s writer fs.SYNC (fsclient.id 2)).status == fs.Full
    fslarge.check s "body" fsextents.OLD 11 1 true
    print "fs: failed replacement preserved old bytes\n"
    return
  }
  assert status == fs.Ok
  let invalid, count = fs.write s writer 9223372036854775800 "overflow"
  assert invalid == fs.Invalid && count == 0
  let boundary = fslarge.EXTENT - 3
  fsclient.put s writer boundary "12345678"
  var expected = arr 8 byte
  for i in 0..expected.len { expected[i] = fslarge.sample (boundary + i) 29 }
  fsclient.put s writer boundary expected
  if cut then {
    print "fs: replacement checkpointed before close\n"
    blobs.stop ()
  }
  sparse s
  let fresh = fsclient.closeok s writer fs.SYNC 2
  let replay = fs.close s writer fs.SYNC (fsclient.id 2)
  assert replay.status == fs.Ok && fs.same replay.info.revision fresh.revision
  fslarge.range s old.file fsextents.OLD boundary 11
  fslarge.range s old.file fsextents.OLD (fsextents.OLD - 17) 11
  fslarge.check s "body" fsextents.NEW 29 2 true
  print "fs: pinned old reader and repeated close verified\n"
}

fn main = exercise false false
