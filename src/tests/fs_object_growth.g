-- A dense file alone needs 16,448 extent objects. Reopen and check every
-- byte on the second boot, using the receipt committed by the first.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let existing = fs.recover s (fs_client.id 1)
  let length = 257 * fs_large.GIB
  if existing.status == fs.Missing then {
    fs_large.create s "capacity" length 1
  } else assert existing.status == fs.Ok
  fs_large.check s "capacity" length 0 1 (existing.status == fs.Ok)
  print "fs: large files verified\n"
}
