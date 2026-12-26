-- The opened child itself stays in the grant while the directory reached
-- through the prefix alias leaves it. A staged writer must recheck that hop.
-- A later move into the grant cannot authorize a historical alias.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var service = fs.Root { tx }
  var session = fs_client.connected (ref service)
  let s = ref session
  let root = fs.lookup s 1
  let team = fs_moves.reader s "team"
  let child = fs_client.save s "team/folder/inner" "old" 30
  let folder = fs_moves.reader s "team/folder"
  let prior = fs_moves.reader s "team/link"
  fs_aliases.metadata s "team/link" fs.EDIT_INFO (fs_aliases.target folder.info) 31
  let fresh = fs.openat s prior.file "inner" fs.READ (fs.any ())
  assert fresh.status == fs.Ok && fresh.info.file == child.file
  fs_namespace.release s fresh.file
  fs_client.reads s prior.file ""
  fs_namespace.release s prior.file
  var scoped = fs_namespace.delegated (ref service) team.info.file
  let external = fs_client.save s "private" "outside" 36
  fs_aliases.metadata s "team/external" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target external) 37
  let status, grant = fs.snapshot (ref service) team.info.file
  assert status == fs.Ok
  var frozen = try grant
  let w = fs_client.opened (ref scoped) "link/inner" fs.WRITE (fs.any ())
  let held = fs_moves.reader (ref scoped) "link/inner"
  let inner = fs_moves.reader s "team/folder/inner"
  let moved = fs.move s inner root "team/safe" 0 (fs_client.id 32)
  assert moved.status == fs.Ok
  assert (fs.move s folder root "outside-directory" 0 (fs_client.id 33)).status == fs.Ok
  assert (fs.close scoped w fs.SYNC (fs_client.id 34)).status == fs.Denied
  assert (fs.list scoped held.file).status == fs.Denied
  fs_client.reads (ref scoped) held.file "old"
  fs_moves.check s "team/safe" moved.info "old"
  fs_aliases.metadata s "team/link" fs.EDIT_INFO fs.Alias { None } 35
  fs_moves.check (ref frozen) "link/inner" child "old"
  fs_moves.missing (ref frozen) "safe"
  let outside = fs.lookup s external.file
  assert (fs.move s outside team "private" 0 (fs_client.id 38)).status == fs.Ok
  fs_client.body (ref scoped) "external" "outside"
  assert (fs.open frozen "external" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.lookup frozen external.file).status == fs.Missing
  fs_namespace.release s outside.file
  fs_namespace.release s folder.file
  fs_namespace.release s inner.file
  print "fs: writer rechecked the moved alias prefix target\n"
}
