-- Init attaches this client to one saved descriptor and moves only the session.
fn main = {
  use std.fs
  let _, boot = endpoint fs.Session
  var s = try recv boot
  assert (fs.open (ref s) "note" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.recover (ref s) fs.RequestId { 17, 1 }).status == fs.Denied
  let mapped, info, bytes = fs.mappayload (ref s)
  assert mapped == fs.Ok && info.file == 0 && fs.same info.revision (fs.any ())
  assert load int info.descriptor 8 == 3 && sys.fs.blobs.same bytes "old"
  print "fs: mapped old through init payload grant\n"
}
