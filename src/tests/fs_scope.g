fn scoped grant std.fs.Session, scope int, ready wchan bool, proceed rchan bool = {
  use std.fs
  var s = grant
  let parent = fs.lookup s scope
  assert parent.status == fs.Ok
  let file = fs_client.save (ref s) "item" "initial" 20
  let r = fs_moves.reader (ref s) "item"
  let w = fs_client.opened (ref s) "item" fs.WRITE (fs.any ())
  let conditional = fs_client.opened (ref s) "item" fs.WRITE file.revision
  fs_client.put (ref s) w 0 "changed"
  assert (fs.move s parent parent "escape" 0 (fs_client.id 21)).status == fs.Denied
  assert (fs.delete s parent.file (fs_client.id 21)).status == fs.Denied
  assert (fs.move s r parent "inside" 0 (fs_client.id 21)).status == fs.Ok
  assert (fs.close s conditional fs.SYNC (fs_client.id 19)).status == fs.Conflict
  assert (fs.recover s (fs_client.id 19)).status == fs.Missing
  let changed = fs_client.closeok (ref s) w fs.SYNC 22
  assert changed.file == file.file
  fs_moves.check (ref s) "inside" changed "changed"
  let pending = fs_client.opened (ref s) "inside" fs.WRITE changed.revision
  fs_client.put (ref s) pending 0 "escaped"
  let absent = fs.openat s r.file "pending/birth" fs.WRITE (fs.any ())
  assert absent.status == fs.Ok
  try send ready true
  assert try recv proceed
  assert (fs.lookup s file.file).status == fs.Missing
  fs_moves.missing (ref s) "inside"
  assert (fs.openat s r.file "child" fs.WRITE (fs.any ())).status == fs.Denied
  assert (fs.list s r.file).status == fs.Denied
  assert (fs.move s r parent "return" 0 (fs_client.id 23)).status == fs.Denied
  assert (fs.move s parent r "return" 0 (fs_client.id 23)).status == fs.Denied
  assert (fs.delete s r.file (fs_client.id 23)).status == fs.Denied
  let denied, n = fs.write s pending 0 "!"
  assert denied == fs.Denied && n == 0
  assert (fs.close s pending fs.SYNC (fs_client.id 23)).status == fs.Denied
  assert (fs.close s absent.file fs.SYNC (fs_client.id 24)).status == fs.Denied
  fs_client.reads (ref s) r.file "initial"
  try send ready true
}

-- The scoped v3 close follows a v4 rename. Its historical receipt survives
-- the later move, deletion and reuse of that name on the same disk.
fn reopened service ref std.fs.Root, s ref std.fs.Session, scope int = {
  use std.fs
  var grant = fs_namespace.delegated service scope
  let before = fs_atomic.saved (ref grant) 20
  let renamed = fs_atomic.saved (ref grant) 21
  let written = fs_atomic.saved (ref grant) 22
  assert fs_moves.samebody before renamed && renamed.revision.serial + 1 == written.revision.serial
  assert before.file == written.file && sys.fs.blobs.same written.descriptor[32..64] (sha256 "changed")
  let moved = fs_atomic.saved s 26
  assert fs_moves.samebody written moved && moved.revision.serial > written.revision.serial
  assert (fs.lookup s moved.file).status == fs.Missing
  let fresh = fs_atomic.saved s 28
  assert fresh.file != moved.file
  fs_moves.check s "outside" fresh "replacement"
  let source = fs_atomic.saved s 10
  let displaced = fs_atomic.saved s 11
  let replacement = fs_atomic.saved s 16
  assert fs_moves.samebody source replacement && replacement.revision.serial > source.revision.serial
  assert (fs.lookup s displaced.file).status == fs.Missing
  fs_moves.check s "b" replacement "source"
  print "fs: leaf replacement and scoped close receipts reopened\n"
}

fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var service = fs.Root { endpointroot }
  var s = fs_client.connected (ref service)
  let previous = fs.recover s (fs_client.id 25)
  if previous.status == fs.Ok then {
    reopened (ref service) (ref s) previous.info.file
    return
  }
  assert previous.status == fs.Missing
  let root = fs.lookup s 1
  let space = fs_client.save (ref s) "scope" "folder" 25
  let grant = fs_namespace.delegated (ref service) space.file
  let notify, ready = channel bool 1
  let proceed, wait = channel bool 1
  let _ = try spawn cell scoped grant space.file notify wait
  assert try recv ready
  let file = fs_moves.reader (ref s) "scope/inside"
  assert (fs.move s file root "outside" 0 (fs_client.id 26)).status == fs.Ok
  try send proceed true
  assert try recv ready
  fs_client.body (ref s) "outside" "changed"
  fs_moves.missing (ref s) "outside/pending"
  let pending = fs_client.opened (ref s) "outside" fs.WRITE (fs.any ())
  fs_client.put (ref s) pending 0 "stale"
  assert (fs.delete s file.file (fs_client.id 27)).status == fs.Ok
  let fresh = fs_client.save (ref s) "outside" "replacement" 28
  assert fresh.file != file.info.file
  assert (fs.close s pending fs.SYNC (fs_client.id 29)).status == fs.Conflict
  fs_moves.check (ref s) "outside" fresh "replacement"
  print "fs: scoped writers verified\n"
}
