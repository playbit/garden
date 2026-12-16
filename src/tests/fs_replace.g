-- Exercise a pinned reader across random writes to a checkpointed edit.
-- Spill a short prefix in another live writer. Read from a hole across
-- its boundary into an allocated extent, and check an earlier overwrite.
fn sparse s ref std.fs.Session = {
  use std.fs sys.fs.blobs
  let f = fs_client.opened s "sparse" fs.WRITE (fs.any ())
  fs_client.put s f 0 "prefix"
  fs_client.put s f (2 * fs_large.EXTENT) "end"
  fs_client.put s f 1 "!"
  fs_client.closeok s f fs.SYNC 3
  let r = fs_client.opened s "sparse" fs.READ (fs.any ())
  var buf = arr 8 byte
  let status, n = fs.read s r (2 * fs_large.EXTENT - 5) buf
  assert status == fs.Ok && n == 8 && blobs.same buf "\0\0\0\0\0end"
  let head, count = fs.read s r 0 buf
  assert head == fs.Ok && count == 8 && blobs.same buf "p!efix\0\0"
  assert (fs.close s r 0 (fs_client.noid ())).status == fs.Ok
}

-- Overwrite two already-checkpointed extents, then restore the pattern.
fn exercise tx wchan std.fs.Attach, cut bool, exhaust bool = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let old = fs.open s "body" fs.READ (fs.any ())
  assert old.status == fs.Ok
  let writer = fs_client.opened s "body" fs.WRITE old.info.revision
  let status = fs_large.stream s writer (if exhaust then fs_large.GIB else fs_extents.NEW) 29
  if exhaust then {
    assert status == fs.Full
    assert (fs.close s writer fs.SYNC (fs_client.id 2)).status == fs.Full
    fs_large.check s "body" fs_extents.OLD 11 1 true
    print "fs: failed replacement preserved old bytes\n"
    return
  }
  assert status == fs.Ok
  let invalid, count = fs.write s writer 9223372036854775800 "overflow"
  assert invalid == fs.Invalid && count == 0
  let boundary = fs_large.EXTENT - 3
  fs_client.put s writer boundary "12345678"
  var expected = arr 8 byte
  for i in 0..expected.len { expected[i] = fs_large.sample (boundary + i) 29 }
  fs_client.put s writer boundary expected
  if cut then {
    print "fs: replacement checkpointed before close\n"
    blobs.stop ()
  }
  sparse s
  let fresh = fs_client.closeok s writer fs.SYNC 2
  let replay = fs.close s writer fs.SYNC (fs_client.id 2)
  assert replay.status == fs.Ok && fs.same replay.info.revision fresh.revision
  fs_large.range s old.file fs_extents.OLD boundary 11
  fs_large.range s old.file fs_extents.OLD (fs_extents.OLD - 17) 11
  fs_large.check s "body" fs_extents.NEW 29 2 true
  print "fs: pinned old reader and repeated close verified\n"
}

fn main tx wchan std.fs.Attach = exercise tx false false
