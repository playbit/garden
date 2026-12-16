fn main endpointroot wchan std.fs.Attach = {
  var root = std.fs.Root { endpointroot }
  var s = fs_client.connected (ref root)
  assert (std.fs.recover s (fs_client.id 11)).status == std.fs.Missing
  fs_client.save (ref s) "Drafts/report" "right report" 21
  fs_client.save (ref s) "Other" "right folder" 22
  fs_client.save (ref s) "body" "right body" 23
  fs_client.save (ref s) "twins.txt" "right twin" 24
  fs_branches.move (ref s) "B" "A/B" 25
  print "fs: second offline branch published\n"
}
