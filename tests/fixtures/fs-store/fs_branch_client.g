-- A client of a project that Init mounted, with its branches or with Main's
-- files alone. Both show what the project had before it had branches.
fn main channelroot wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { channelroot }
  var s = fs_client.connected (ref root)
  let main = fs.open (ref s) "Main" fs.READ (fs.any ())
  if main.status == fs.Missing then {
    let kept = fs.recover (ref s) (fs_client.id 13)
    assert kept.status == fs.Ok && (fs.lookup (ref s) kept.info.file).status == fs.Ok
    print "fs: the mount shows Main alone\n"
    return
  }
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
