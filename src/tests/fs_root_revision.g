-- Check the archive contract independent of the service's token constructor.
fn initial info std.fs.FileInfo = {
  assert info.file == 1 && info.revision.serial == 18446744073709551615
  assert info.revision.epoch[0] == load u64 info.filesystem 0
  assert info.revision.epoch[1] == load u64 info.filesystem 8
}

-- Three boots hold the root's untouched revision across a remount, edit it
-- through an alias, and recover both the earlier and later receipts.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fs_client.connected (ref service)
  let root = fs.lookup s 1
  assert root.status == fs.Ok && !fs.same root.info.revision (fs.any ())
  let prior = fs.recover s (fs_client.id 51)
  if prior.status == fs.Missing then {
    initial root.info
    fs_aliases.metadata (ref s) "root-link" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target root.info) 50
    let unchanged = fs_aliases.metadata (ref s) "root-link" fs.EDIT_INFO (fs_aliases.kind "") 51
    assert unchanged.file == 1 && fs.same root.info.revision unchanged.revision
    print "fs: retained the root's initial revision\n"
    return
  }
  assert prior.status == fs.Ok
  initial prior.info
  let edit = fs.recover s (fs_client.id 52)
  if edit.status == fs.Missing then {
    assert fs.same root.info.revision prior.info.revision
    let reader = fs_client.opened (ref s) "root-link" fs.READ prior.info.revision
    fs_client.reads (ref s) reader ""
    fs_namespace.release (ref s) reader
    let waiting = fs_client.opened (ref s) "root-link" fs.WRITE prior.info.revision
    let fresh = fs_client.save (ref s) "root-link" "updated" 52
    assert fresh.file == 1 && !fs.same prior.info.revision fresh.revision
    assert (fs.close s waiting fs.SYNC (fs_client.id 53)).status == fs.Conflict
    print "fs: competing edit invalidated the root writer\n"
  } else {
    assert edit.status == fs.Ok && fs_moves.samebody root.info edit.info
    assert fs.same root.info.revision edit.info.revision
    fs_client.body (ref s) "root-link" "updated"
    print "fs: initial and edited root receipts reopened\n"
  }
  assert (fs.open s "root-link" fs.READ prior.info.revision).status == fs.Conflict
  assert (fs.open s "root-link" fs.WRITE prior.info.revision).status == fs.Conflict
  assert (fs.recover s (fs_client.id 53)).status == fs.Missing
}
