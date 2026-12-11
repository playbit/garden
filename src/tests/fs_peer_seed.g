fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let team = fs_client.save (ref s) "team" "common" 1
  assert team.file == 100
  fs_peer_left.author team
  print "fspeer: filesystem "
  blobs.hex team.filesystem
  print "\n"
  var t = fs_namespace.delegated (ref root) team.file
  fs_client.save (ref t) "Drafts" "folder" 2
  fs_client.save (ref t) "Drafts/report" "old" 3
  fs_client.save (ref t) "Drafts/notes" "notes" 4
  fs_client.save (ref t) "A" "a" 5
  fs_client.save (ref t) "B" "b" 6
  let body = fs_client.save (ref t) "body" "base" 7
  fs_aliases.metadata (ref t) "gate" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target body) 8
  fs_client.save (ref t) "mix" "old mix" 9
  fs_client.save (ref t) "Other/child" "gone" 10
  fs_client.save (ref t) "branchlink" "own" 40
  let link = fs_atomic.saved (ref t) 8
  fs_aliases.metadata (ref t) "chain" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target link) 41
  print "fspeer: shared base committed\n"
}
