fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  assert (fs.open s "body" fs.READ (fs.any ())).status == fs.Damaged
  let old = fs.recover s (fsclient.id 1)
  assert old.status == fs.Ok
  let status, grant = fs.pin root old.info.blob
  assert status == fs.Ok
  var session = try grant
  let mapped, _, bytes = fs.mappayload session
  assert mapped == fs.Ok && bytes.len == fsextents.OLD
  assert sys.fs.blobs.same (sha256 bytes) old.info.descriptor[32..64]
  print "fs: damaged extent rejected and historical pin intact\n"
}
