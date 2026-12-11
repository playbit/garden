-- Verify an existing replacement fixture through an ordinary mounted fs.
const OLD int = 2 * fs_large.EXTENT + 17

const NEW int = 3 * fs_large.EXTENT + 41

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let old = fs.recover s (fs_client.id 1)
  assert old.status == fs.Ok && load int old.info.descriptor 8 == OLD
  let new = fs.recover s (fs_client.id 2)
  if new.status == fs.Ok then {
    assert new.info.file == old.info.file
    assert load int new.info.descriptor 16 == load int old.info.descriptor 16
    fs_large.check s "body" NEW 29 2 true
    print "fs: new replacement visible\n"
  } else {
    assert new.status == fs.Missing
    fs_large.check s "body" OLD 11 1 true
    print "fs: prior revision visible\n"
  }
}
