fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var root = fs.Root { endpointroot }
  var s = fsclient.connected (ref root)
  assert (fs.recover s (fsclient.id 11)).status == fs.Missing
  fsclient.save (ref s) "Drafts/report" "right report" 21
  fsclient.save (ref s) "Other" "right folder" 22
  fsclient.save (ref s) "body" "right body" 23
  fsclient.save (ref s) "twins.txt" "right twin" 24
  fsbranches.move (ref s) "B" "A/B" 25
  print "fs: second offline branch published\n"
}
