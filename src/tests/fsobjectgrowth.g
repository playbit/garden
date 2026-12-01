-- A dense file alone needs 16,448 extent objects. Reopen and check every
-- byte on the second boot, using the receipt committed by the first.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  let existing = fs.recover s (fsclient.id 1)
  let length = 257 * fslarge.GIB
  if existing.status == fs.Missing then {
    fslarge.create s "capacity" length 1
  } else assert existing.status == fs.Ok
  fslarge.check s "capacity" length 0 1 (existing.status == fs.Ok)
  print "fs: large files verified\n"
}
