-- The two-mount fixture has charged one of the destination's fixed tables.
fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var source = fsclient.connected (ref service)
  var dest = fsnamespace.delegated (ref service) (-1)
  let saved = fsclient.save (ref source) "file" "new bytes" 1
  let file = fsmoves.reader (ref source) "file"
  let root = fs.lookup dest 1
  let refused = fs.copybetween (ref source) file (ref dest) root "copy" 0 (fsclient.id 2)
  assert refused.status == fs.Full && (fs.recover dest (fsclient.id 2)).status == fs.Missing
  fsmoves.missing (ref dest) "copy"
  let available, grant = fs.connect (ref service) true saved.blob (-1)
  assert available == fs.Unavailable
  print "fs: full publication table refused before retaining the imported blob\n"
}
