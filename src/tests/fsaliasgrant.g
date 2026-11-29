-- The opened child itself stays in the grant while the directory reached
-- through the prefix alias leaves it. A staged writer must recheck that hop.
fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var session = fsclient.connected (ref service)
  let s = ref session
  let root = fs.lookup s 1
  let team = fsmoves.reader s "team"
  let child = fsclient.save s "team/folder/inner" "old" 30
  let folder = fsmoves.reader s "team/folder"
  let prior = fsmoves.reader s "team/link"
  let linked = fsaliases.metadata s "team/link" fs.EDIT_INFO (fsaliases.target folder.info) 31
  let fresh = fs.openat s prior.file "inner" fs.READ (fs.any ())
  assert fresh.status == fs.Ok && fresh.info.file == child.file
  fsnamespace.release s fresh.file
  fsclient.reads s prior.file ""
  fsnamespace.release s prior.file
  var scoped = fsnamespace.delegated (ref service) team.info.file
  let w = fsclient.opened (ref scoped) "link/inner" fs.WRITE (fs.any ())
  let held = fsmoves.reader (ref scoped) "link/inner"
  let inner = fsmoves.reader s "team/folder/inner"
  let moved = fs.move s inner root "team/safe" 0 (fsclient.id 32)
  assert moved.status == fs.Ok
  assert (fs.move s folder root "outside-directory" 0 (fsclient.id 33)).status == fs.Ok
  assert (fs.close scoped w fs.SYNC (fsclient.id 34)).status == fs.Denied
  assert (fs.list scoped held.file).status == fs.Denied
  fsclient.reads (ref scoped) held.file "old"
  fsmoves.check s "team/safe" moved.info "old"
  let clear = fsaliases.metadata s "team/link" fs.EDIT_INFO fs.Alias { None } 35
  fsnamespace.release s folder.file
  fsnamespace.release s inner.file
  print "fs: writer rechecked the moved alias prefix target\n"
}
