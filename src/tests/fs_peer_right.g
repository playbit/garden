-- The other writer uses the same request IDs, as two copies of a disk can.
fn main tx wchan std.fs.Attach = {
  var root = std.fs.Root { tx }
  var t = fs_namespace.delegated (ref root) 100
  let report = fs_client.save (ref t) "Drafts/report" "right report" 11
  fs_peer_left.author report
  fs_client.save (ref t) "Other" "right folder" 12
  fs_client.save (ref t) "body" "right body" 13
  fs_client.save (ref t) "twins.txt" "right twin" 14
  fs_peer_left.move (ref t) "B" "A/B" 15
  fs_peer_left.move (ref t) "mix" "renamed" 16
  fs_client.save (ref t) "branchlink/child" "kept" 17
  print "fspeer: right committed\n"
}
