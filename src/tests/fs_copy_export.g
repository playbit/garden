-- The archive has a missing sealed-empty blob or unreadable child payload.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fs_client.connected (ref service)
  let root = fs.lookup s 1
  let parent = fs_aliases.inspect (ref s) root.file "parent"
  let child = fs_aliases.inspect (ref s) parent.file "child"
  let wanted = if load int child.info.descriptor 8 == 0 then fs.Unavailable else fs.Damaged
  let prepared = fs_copy_cross.pending (ref s) root "copy" 0 1
  var failed = fs.call s { op = fs.COPY_EXPORT, file = parent.file, expected = prepared.file, filesystem = parent.info.filesystem }
  assert failed.status == wanted && failed.count == 0
  if let _ = failed.memory then panic "unexpected export data"
  assert (fs.recover s (fs_client.id 1)).status == fs.Missing
  fs_moves.missing (ref s) "copy"
  print "fs: source refused unverified blob at export\n"
}
