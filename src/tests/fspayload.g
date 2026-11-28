-- Init attaches this client to one saved descriptor and moves only the session.
fn main = {
  let unused, boot = endpoint std.fs.Session
  var s = try recv boot
  assert (std.fs.open (ref s) "note" std.fs.READ (std.fs.any ())).status == std.fs.Denied
  assert (std.fs.recover (ref s) std.fs.RequestId { 17, 1 }).status == std.fs.Denied
  var r = std.fs.mappayload (ref s)
  assert r.status == std.fs.Ok && r.info.file == 0 && std.fs.same r.info.revision (std.fs.any ())
  if let m = r.memory then {
    let bytes = try map m
    assert load int r.info.descriptor 8 == 3 && sys.fs.blobs.same bytes[0..3] "old"
  } else panic "expected a payload grant"
  print "fs: mapped old through init payload grant\n"
}
