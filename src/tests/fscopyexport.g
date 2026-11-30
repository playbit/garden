-- The archive has a missing sealed-empty blob or unreadable child payload.
fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fsclient.connected (ref service)
  let root = fs.lookup s 1
  let parent = fsaliases.inspect (ref s) root.file "parent"
  let child = fsaliases.inspect (ref s) parent.file "child"
  let wanted = if load int child.info.descriptor 8 == 0 then fs.Unavailable else fs.Damaged
  let prepared = fscopycross.pending (ref s) root "copy" 0 1
  var failed = fs.call s fs.Request { op = fs.COPY_EXPORT, file = parent.file, expected = prepared.file, filesystem = parent.info.filesystem }
  assert failed.status == wanted && failed.count == 0
  if let packet = failed.memory then panic "unexpected export data"
  assert (fs.recover s (fsclient.id 1)).status == fs.Missing
  fsmoves.missing (ref s) "copy"
  print "fs: source refused unverified blob at export\n"
}
