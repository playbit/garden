-- Verify an existing replacement fixture through an ordinary mounted fs.
const OLD int = 2 * fslarge.EXTENT + 17

const NEW int = 3 * fslarge.EXTENT + 41

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  let old = fs.recover s (fsclient.id 1)
  assert old.status == fs.Ok && load int old.info.descriptor 8 == OLD
  let new = fs.recover s (fsclient.id 2)
  if new.status == fs.Ok then {
    assert new.info.file == old.info.file
    assert load int new.info.descriptor 16 == load int old.info.descriptor 16
    fslarge.check s "body" NEW 29 2 true
    print "fs: new replacement visible\n"
  } else {
    assert new.status == fs.Missing
    fslarge.check s "body" OLD 11 1 true
    print "fs: prior revision visible\n"
  }
}
