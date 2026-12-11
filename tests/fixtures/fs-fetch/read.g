fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let status, grant = fs.session root
  if status == fs.Denied then {
    print "receiver: account denied a filesystem session\n"
    return
  }
  assert status == fs.Ok
  var s = try grant
  let selected = fs.open s "received" fs.READ (fs.any ())
  if selected.status == fs.Denied || selected.status == fs.Stale || selected.status == fs.Offline then {
    let next = fs.open s "received" fs.READ (fs.any ())
    assert next.status == fs.Offline || next.status == fs.Denied || next.status == fs.Stale
    let fresh, _ = fs.session root
    assert fresh == fs.Denied
    print "receiver: old session retired and mounted filesystem denied fresh attach\n"
    return
  }
  if selected.status == fs.Unavailable then {
    print "receiver: file pending while offline\n"
    return
  }
  assert selected.status == fs.Ok && selected.info.file == 1000
  assert sys.fs.blobs.same selected.info.descriptor (incoming.descriptor ())
  fs_client.reads s selected.file (incoming.text ())
  assert (fs.close s selected.file 0 (fs_client.noid ())).status == fs.Ok
  let forged = fs.open s "wrong times" fs.READ (fs.any ())
  assert forged.status == fs.Damaged
  print "receiver: verified signed file and refused substituted timestamps\n"
}
