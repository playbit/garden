fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected root
  let f = fsclient.opened s "body" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  assert fslarge.stream s f fsextents.OLD 11 == fs.Ok
  fsclient.closeok s f fs.SYNC 1
  print "fs: seeded original revision\n"
}
