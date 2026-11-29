-- Init attaches this client to one saved descriptor and moves only the session.
fn main = {
  use std.fs
  let unused, boot = endpoint fs.Session
  var s = try recv boot
  assert (fs.open (ref s) "note" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.recover (ref s) fs.RequestId { 17, 1 }).status == fs.Denied
  var r = fs.mappayload (ref s)
  assert r.status == fs.Ok && r.info.file == 0 && fs.same r.info.revision (fs.any ())
  if let m = r.memory then {
    let bytes = try map m
    assert load int r.info.descriptor 8 == 3 && sys.fs.blobs.same bytes[0..3] "old"
  } else panic "expected a payload grant"
  print "fs: mapped old through init payload grant\n"
}
