fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  assert (fs.open (ref s) "Weather station" fs.READ (fs.any ())).status == fs.Missing
  if (fs.recover (ref s) (fs_client.id 1)).status == fs.Missing then {
    let private = fs_client.save (ref s) "Clock" "private time zone" 1
    assert private.file == 100
    fs_peer_left.author private
  }
  fs_client.body (ref s) "Clock" "private time zone"
}
