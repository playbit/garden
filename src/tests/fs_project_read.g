fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  assert (fs.open (ref s) "Clock" fs.READ (fs.any ())).status == fs.Missing
  let first = fs_atomic.saved (ref s) 2
  let last = fs_atomic.saved (ref s) 3
  assert first.file == 101 && last.file == first.file
  assert !fs.same first.revision last.revision && last.revision.serial == 3
  let lookup = fs.lookup (ref s) 101
  assert lookup.status == fs.Unavailable
  assert fs.same lookup.info.revision last.revision
  assert sys.fs.blobs.same lookup.info.blob last.blob
  fs_peer_left.author last
}
