fn scoped grant std.fs.Session, scope int, ready wchan bool, proceed rchan bool = {
  var s = grant
  let parent = std.fs.lookup s scope
  assert parent.status == std.fs.Ok
  let file = fsclient.save (ref s) "item" "initial" 20
  let r = fsmoves.reader (ref s) "item"
  let w = fsclient.opened (ref s) "item" std.fs.WRITE (std.fs.any ())
  let conditional = fsclient.opened (ref s) "item" std.fs.WRITE file.revision
  fsclient.put (ref s) w 0 "changed"
  assert (std.fs.move s parent parent "escape" 0 (fsclient.id 21)).status == std.fs.Denied
  assert (std.fs.delete s parent.file (fsclient.id 21)).status == std.fs.Denied
  assert (std.fs.move s r parent "inside" 0 (fsclient.id 21)).status == std.fs.Ok
  assert (std.fs.close s conditional std.fs.SYNC (fsclient.id 19)).status == std.fs.Conflict
  assert (std.fs.recover s (fsclient.id 19)).status == std.fs.Missing
  let changed = fsclient.closeok (ref s) w std.fs.SYNC 22
  assert changed.file == file.file
  fsmoves.check (ref s) "inside" changed "changed"
  let pending = fsclient.opened (ref s) "inside" std.fs.WRITE changed.revision
  fsclient.put (ref s) pending 0 "escaped"
  let absent = std.fs.openat s r.file "pending/birth" std.fs.WRITE (std.fs.any ())
  assert absent.status == std.fs.Ok
  try send ready true
  assert try recv proceed
  assert (std.fs.lookup s file.file).status == std.fs.Missing
  fsmoves.missing (ref s) "inside"
  assert (std.fs.openat s r.file "child" std.fs.WRITE (std.fs.any ())).status == std.fs.Denied
  assert (std.fs.list s r.file).status == std.fs.Denied
  assert (std.fs.move s r parent "return" 0 (fsclient.id 23)).status == std.fs.Denied
  assert (std.fs.move s parent r "return" 0 (fsclient.id 23)).status == std.fs.Denied
  assert (std.fs.delete s r.file (fsclient.id 23)).status == std.fs.Denied
  let denied, n = std.fs.write s pending 0 "!"
  assert denied == std.fs.Denied && n == 0
  assert (std.fs.close s pending std.fs.SYNC (fsclient.id 23)).status == std.fs.Denied
  assert (std.fs.close s absent.file std.fs.SYNC (fsclient.id 24)).status == std.fs.Denied
  fsclient.reads (ref s) r.file "initial"
  try send ready true
}

-- The scoped v3 close follows a v4 rename. Its historical receipt survives
-- the later move, deletion and reuse of that name on the same disk.
fn reopened service ref std.fs.Root, s ref std.fs.Session, scope int = {
  var grant = fsnamespace.delegated service scope
  let before = fsatomic.saved (ref grant) 20
  let renamed = fsatomic.saved (ref grant) 21
  let written = fsatomic.saved (ref grant) 22
  assert fsmoves.samebody before renamed && renamed.revision.serial + 1 == written.revision.serial
  assert before.file == written.file && sys.fs.blobs.same written.descriptor[32..64] (sha256 "changed")
  let moved = fsatomic.saved s 26
  assert fsmoves.samebody written moved && moved.revision.serial > written.revision.serial
  assert (std.fs.lookup s moved.file).status == std.fs.Missing
  let fresh = fsatomic.saved s 28
  assert fresh.file != moved.file
  fsmoves.check s "outside" fresh "replacement"
  let source = fsatomic.saved s 10
  let displaced = fsatomic.saved s 11
  let replacement = fsatomic.saved s 16
  assert fsmoves.samebody source replacement && replacement.revision.serial > source.revision.serial
  assert (std.fs.lookup s displaced.file).status == std.fs.Missing
  fsmoves.check s "b" replacement "source"
  print "fs: leaf replacement and scoped close receipts reopened\n"
}

fn main = {
  let endpointroot, unused = endpoint std.fs.Attach
  var service = std.fs.Root { endpointroot }
  var s = fsclient.connected (ref service)
  let previous = std.fs.recover s (fsclient.id 25)
  if previous.status == std.fs.Ok then {
    reopened (ref service) (ref s) previous.info.file
    return
  }
  assert previous.status == std.fs.Missing
  let root = std.fs.lookup s 1
  let space = fsclient.save (ref s) "scope" "folder" 25
  let grant = fsnamespace.delegated (ref service) space.file
  let notify, ready = channel bool 1
  let proceed, wait = channel bool 1
  let child = try spawn scoped grant space.file notify wait
  assert try recv ready
  let file = fsmoves.reader (ref s) "scope/inside"
  assert (std.fs.move s file root "outside" 0 (fsclient.id 26)).status == std.fs.Ok
  try send proceed true
  assert try recv ready
  fsclient.body (ref s) "outside" "changed"
  fsmoves.missing (ref s) "outside/pending"
  let pending = fsclient.opened (ref s) "outside" std.fs.WRITE (std.fs.any ())
  fsclient.put (ref s) pending 0 "stale"
  assert (std.fs.delete s file.file (fsclient.id 27)).status == std.fs.Ok
  let fresh = fsclient.save (ref s) "outside" "replacement" 28
  assert fresh.file != file.info.file
  assert (std.fs.close s pending std.fs.SYNC (fsclient.id 29)).status == std.fs.Conflict
  fsmoves.check (ref s) "outside" fresh "replacement"
  print "fs: scoped writers verified\n"
}
