-- A client of a project that Init mounted with branches. The first boot
-- founds Main and later ones find it, whether or not Init names branches.
fn main channelroot wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { channelroot }
  var s = fs_client.connected (ref root)
  let main = fs.open (ref s) "Main" fs.READ (fs.any ())
  assert main.status == fs.Ok
  let status, view = fs.branch (ref root) main.info.file
  assert status == fs.Ok
  var trunk = try view
  let kept = fs.recover (ref trunk) (fs_client.id 13)
  assert kept.status == fs.Ok
  let copied = fs.lookup (ref trunk) kept.info.file
  assert copied.status == fs.Ok
  let shown, bytes = fs.revision (ref trunk)
  assert shown == fs.Ok && sys.fs.blobs.same (sha256 bytes) main.info.descriptor[32..64]
  print "fs: Main kept the project's files and receipts\n"
}
