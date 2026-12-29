-- Read the project on the disk that made its saves or on one that received
-- them. Only the device that made the two requests has receipts for them, so
-- the first save's body goes by its contents and the time the file was made.
fn main tx wchan std.fs.Attach = {
  use std.fs sys.fs.blobs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  assert (fs.open (ref s) "Clock" fs.READ (fs.any ())).status == fs.Missing
  let lookup = fs.lookup (ref s) 101
  assert lookup.status == fs.Ok
  let last = lookup.info
  assert last.revision.serial == 3
  let made = load int last.descriptor 16
  let first = sha256 (fs.blobinfo 7 made made (sha256 "Celsius"))
  let one = fs.recover (ref s) (fs_client.id 2)
  let two = fs.recover (ref s) (fs_client.id 3)
  assert one.status == two.status
  if one.status == fs.Ok then {
    assert one.info.file == 101 && blobs.same one.info.blob first
    assert fs.same two.info.revision last.revision && blobs.same two.info.blob last.blob
    print "fspeer: both saves have receipts\n"
  } else {
    assert one.status == fs.Missing
    print "fspeer: neither save has a receipt\n"
  }
  fs_client.reads (ref s) lookup.file "Fahrenheit"
  fs_client.body (ref s) "Weather station" "project"
  let granted, pin = fs.pin (ref root) first
  assert granted == fs.Ok
  var reader = try pin
  let mapped, info, old = fs.mappayload (ref reader)
  assert mapped == fs.Ok && blobs.same old "Celsius" && blobs.same info.blob first
  assert (fs.lookup reader last.file).status == fs.Denied
  fs_peer_left.author last
}
