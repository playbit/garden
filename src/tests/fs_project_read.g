fn main tx wchan std.fs.Attach = {
  use std.fs sys.fs.blobs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  assert (fs.open (ref s) "Clock" fs.READ (fs.any ())).status == fs.Missing
  let first = fs_atomic.saved (ref s) 2
  let last = fs_atomic.saved (ref s) 3
  assert first.file == 101 && last.file == first.file
  assert !fs.same first.revision last.revision && last.revision.serial == 3
  let lookup = fs.lookup (ref s) 101
  assert lookup.status == fs.Ok
  fs_client.reads (ref s) lookup.file "Fahrenheit"
  fs_client.body (ref s) "Weather station" "project"
  let granted, pin = fs.pin (ref root) first.blob
  assert granted == fs.Ok
  var reader = try pin
  let mapped, info, old = fs.mappayload (ref reader)
  assert mapped == fs.Ok && blobs.same old "Celsius" && blobs.same info.blob first.blob
  assert (fs.lookup reader last.file).status == fs.Denied
  assert fs.same lookup.info.revision last.revision
  assert blobs.same lookup.info.blob last.blob
  fs_peer_left.author last
}
