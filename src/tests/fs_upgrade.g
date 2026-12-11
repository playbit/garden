-- Open the mixed legacy prefix, then publish the first new-format edit.
fn main = {
  use std.fs
  let attach, _ = endpoint fs.Attach
  var root = fs.Root { attach }
  var s = fs_client.connected (ref root)
  var grant = fs_namespace.delegated (ref root) 314
  let scoped = fs_atomic.saved (ref grant) 103
  assert scoped.file == 315 && scoped.revision.serial == 3
  assert (fs.recover (ref s) (fs_client.id 103)).status == fs.Missing
  let renamed = fs_atomic.saved (ref grant) 104
  let typed = fs_atomic.saved (ref grant) 105
  let copied = fs_atomic.saved (ref grant) 106
  assert renamed.file == 315 && sys.fs.blobs.same typed.kind "note" && copied.file == 316
  fs_moves.check (ref grant) "b" typed "abc"
  fs_moves.check (ref grant) "copy" copied "abc"
  let old = fs.recover s (fs_client.id 42)
  assert old.status == fs.Ok && old.info.file == 313
  assert old.info.revision.epoch[0] == 11 && old.info.revision.epoch[1] == 12 && old.info.revision.serial == 1
  let digest = blobs.digest "3effe77ddc28fbd26ac636d164b1b2fe715d34133c24da3a0a5e452abfff86b8"
  assert sys.fs.blobs.same old.info.blob digest
  let fresh = fs.open s "legacy" fs.READ (fs.any ())
  assert fresh.status == fs.Ok && fresh.info.file == old.info.file
  let newer = fs.recover s (fs_client.id 43)
  if newer.status == fs.Missing then {
    assert fs.same fresh.info.revision old.info.revision
    fs_client.reads s fresh.file "abc"
    let writer = fs_client.opened (ref s) "legacy" fs.WRITE fresh.info.revision
    fs_client.put (ref s) writer 0 "v7"
    let update = fs_client.closeok (ref s) writer fs.SYNC 43
    assert update.file == old.info.file && update.revision.serial == 7
    print "fs: v7 replaced v1 after mixed v1-v6 replay\n"
  } else {
    assert newer.status == fs.Ok && newer.info.file == old.info.file && newer.info.revision.serial == 7
    assert fs.same newer.info.revision fresh.info.revision
    fs_client.reads s fresh.file "v7"
    print "fs: v1-v6 receipts and v7 replacement reopened\n"
  }
  let saved = fs.recover s (fs_client.id 43)
  assert saved.status == fs.Ok && saved.info.file == 313 && saved.info.revision.serial == 7
  assert sys.fs.blobs.same saved.info.descriptor[32..64] (sha256 "v7")
  assert (fs.close s fresh.file 0 { }).status == fs.Ok
}
