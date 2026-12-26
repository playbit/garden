-- The first boot creates Weather. The next edits it after a private Clock boot.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  assert (fs.open (ref s) "Clock" fs.READ (fs.any ())).status == fs.Missing
  let birth = fs.recover (ref s) (fs_client.id 1)
  if birth.status == fs.Missing then {
    let project = fs_client.save (ref s) "Weather station" "project" 1
    assert project.file == 100
    let report = fs_client.save (ref s) "Weather station/display" "Celsius" 2
    assert report.file == 101
    fs_peer_left.author report
    print "fspeer: filesystem "
    blobs.hex report.filesystem
    print "\n"
  } else {
    assert birth.status == fs.Ok && birth.info.file == 100
    fs_client.body (ref s) "Weather station/display" "Celsius"
    let report = fs_client.save (ref s) "Weather station/display" "Fahrenheit" 3
    assert report.file == 101 && report.revision.serial == 3
    fs_peer_left.author report
  }
}
