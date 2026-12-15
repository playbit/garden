-- The two-mount fixture has charged one of the destination's fixed tables.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var source = fs_client.connected (ref service)
  var dest = fs_namespace.delegated (ref service) (-1)
  let saved = fs_client.save (ref source) "file" "new bytes" 1
  let file = fs_moves.reader (ref source) "file"
  let root = fs.lookup dest 1
  let refused = fs.copybetween (ref source) file (ref dest) root "copy" 0 (fs_client.id 2)
  assert refused.status == fs.Full && (fs.recover dest (fs_client.id 2)).status == fs.Missing
  fs_moves.missing (ref dest) "copy"
  let available, _ = fs.connect (ref service) fs.Payload saved.blob (-1)
  assert available == fs.Unavailable
  print "fs: full publication table refused before retaining the imported blob\n"
}
