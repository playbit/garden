-- Check the v1 receipt on both mounts, including after a v2 replacement.
fn main = {
  use std.fs
  let attach, unused = endpoint fs.Attach
  var root = fs.Root { attach }
  var s = fsclient.connected (ref root)
  let old = fs.recover s (fsclient.id 42)
  assert old.status == fs.Ok && old.info.file == 313
  assert old.info.revision.epoch[0] == 11 && old.info.revision.epoch[1] == 12 && old.info.revision.serial == 1
  let digest = blobs.digest "3effe77ddc28fbd26ac636d164b1b2fe715d34133c24da3a0a5e452abfff86b8"
  assert sys.fs.blobs.same old.info.blob digest
  let fresh = fs.open s "legacy" fs.READ (fs.any ())
  assert fresh.status == fs.Ok && fresh.info.file == old.info.file
  let newer = fs.recover s (fsclient.id 43)
  if newer.status == fs.Missing then {
    assert fs.same fresh.info.revision old.info.revision
    fsclient.reads s fresh.file "abc"
    let update = fsclient.save s "legacy" "v2" 43
    assert update.file == old.info.file && update.revision.serial == 2
    print "fs: v2 replaced v1\n"
  } else {
    assert newer.status == fs.Ok && newer.info.file == old.info.file && newer.info.revision.serial == 2
    assert fs.same newer.info.revision fresh.info.revision
    fsclient.reads s fresh.file "v2"
    print "fs: v1 receipt and v2 replacement reopened\n"
  }
  assert (fs.close s fresh.file 0 fs.RequestId { }).status == fs.Ok
}
