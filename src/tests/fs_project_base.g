-- Both sides replaced display with Fahrenheit and published receipt 3.
-- The retained prefix still selects the seed's assignment and receipts.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let seed = fs_atomic.saved (ref s) 2
  assert seed.file == 101 && seed.revision.serial == 2
  assert (fs.recover (ref s) (fs_client.id 3)).status == fs.Missing
  fs_client.body (ref s) "Weather station/display" "Celsius"
  let target = fs.FileRef { seed.filesystem, seed.file }
  assert (fs.replace (ref s) target seed.revision).status == fs.Denied
  assert (fs.open (ref s) "Weather station/display" fs.WRITE (fs.any ())).status == fs.Denied
  assert fs.wait (ref s) target seed.revision == fs.Denied
  fs_peer_left.author seed
}
