fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let f = fs_client.opened s "body" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  assert fs_large.stream s f fs_extents.OLD 11 == fs.Ok
  fs_client.closeok s f fs.SYNC 1
  print "fs: seeded original revision\n"
}
