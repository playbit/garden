fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected (ref root)
  let team = fsclient.save (ref s) "team" "common" 1
  assert team.file == 100
  fspeerleft.author team
  print "fspeer: filesystem "
  blobs.hex team.filesystem
  print "\n"
  var t = fsnamespace.delegated (ref root) team.file
  fsclient.save (ref t) "Drafts" "folder" 2
  fsclient.save (ref t) "Drafts/report" "old" 3
  fsclient.save (ref t) "Drafts/notes" "notes" 4
  fsclient.save (ref t) "A" "a" 5
  fsclient.save (ref t) "B" "b" 6
  let body = fsclient.save (ref t) "body" "base" 7
  fsaliases.metadata (ref t) "gate" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target body) 8
  fsclient.save (ref t) "mix" "old mix" 9
  fsclient.save (ref t) "Other/child" "gone" 10
  fsclient.save (ref t) "branchlink" "own" 40
  let link = fsatomic.saved (ref t) 8
  fsaliases.metadata (ref t) "chain" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target link) 41
  print "fspeer: shared base committed\n"
}
