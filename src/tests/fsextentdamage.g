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
  var reply = fs.mappayload session
  assert reply.status == fs.Ok
  if let mem = reply.memory then {
    let bytes = try map mem
    assert sys.fs.blobs.same (sha256 bytes[0..fsextents.OLD]) old.info.descriptor[32..64]
  } else panic "missing pin"
  print "fs: damaged extent rejected and historical pin intact\n"
}
