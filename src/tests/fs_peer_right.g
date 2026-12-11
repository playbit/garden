fn main = {
  let tx, _ = endpoint std.fs.Attach
  var root = std.fs.Root { tx }
  var t = fs_namespace.delegated (ref root) 100
  let report = fs_client.save (ref t) "Drafts/report" "right report" 21
  fs_peer_left.author report
  fs_client.save (ref t) "Other" "right folder" 22
  fs_client.save (ref t) "body" "right body" 23
  fs_client.save (ref t) "twins.txt" "right twin" 24
  fs_peer_left.move (ref t) "B" "A/B" 25
  fs_peer_left.move (ref t) "mix" "renamed" 26
  fs_client.save (ref t) "branchlink/child" "kept" 27
  print "fspeer: right committed\n"
}
