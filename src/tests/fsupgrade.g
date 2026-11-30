-- Open the mixed legacy prefix, then publish the first new-format edit.
fn main = {
  use std.fs
  let attach, unused = endpoint fs.Attach
  var root = fs.Root { attach }
  var s = fsclient.connected (ref root)
  var grant = fsnamespace.delegated (ref root) 314
  let scoped = fsatomic.saved (ref grant) 103
  assert scoped.file == 315 && scoped.revision.serial == 3
  assert (fs.recover (ref s) (fsclient.id 103)).status == fs.Missing
  let renamed = fsatomic.saved (ref grant) 104
  let typed = fsatomic.saved (ref grant) 105
  let copied = fsatomic.saved (ref grant) 106
  assert renamed.file == 315 && sys.fs.blobs.same typed.kind "note" && copied.file == 316
  fsmoves.check (ref grant) "b" typed "abc"
  fsmoves.check (ref grant) "copy" copied "abc"
  let pinned = fs.result (fs.call grant fs.Request { op = fs.VERIFY_SAVE, request = fsclient.id 107 })
  assert pinned.status == fs.Ok && pinned.info.file == 317 && pinned.info.revision.serial == 7
  assert fsmoves.samebody pinned.info (fsatomic.saved (ref grant) 107)
  fsmoves.check (ref grant) "held" pinned.info "abc"
  assert (fs.recover s (fsclient.id 107)).status == fs.Missing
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
    let writer = fsclient.opened (ref s) "legacy" fs.WRITE fresh.info.revision
    fsclient.put (ref s) writer 0 "v7"
    let update = fsclient.closeok (ref s) writer fs.SYNC_SAVE 43
    assert update.file == old.info.file && update.revision.serial == 8
    print "fs: v7 replaced v1 after mixed v1-v6 replay\n"
  } else {
    assert newer.status == fs.Ok && newer.info.file == old.info.file && newer.info.revision.serial == 8
    assert fs.same newer.info.revision fresh.info.revision
    fsclient.reads s fresh.file "v7"
    print "fs: v1-v6 receipts and v7 replacement reopened\n"
  }
  let saved = fs.result (fs.call s fs.Request { op = fs.VERIFY_SAVE, request = fsclient.id 43 })
  assert saved.status == fs.Ok && saved.info.file == 313 && saved.info.revision.serial == 8
  assert sys.fs.blobs.same saved.info.descriptor[32..64] (sha256 "v7")
  assert (fs.close s fresh.file 0 fs.RequestId { }).status == fs.Ok
}
