fn main = {
  let tx, _ = endpoint std.fs.Attach
  var root = std.fs.Root { tx }
  var t = fsnamespace.delegated (ref root) 100
  let report = fsclient.save (ref t) "Drafts/report" "right report" 21
  fspeerleft.author report
  fsclient.save (ref t) "Other" "right folder" 22
  fsclient.save (ref t) "body" "right body" 23
  fsclient.save (ref t) "twins.txt" "right twin" 24
  fspeerleft.move (ref t) "B" "A/B" 25
  fspeerleft.move (ref t) "mix" "renamed" 26
  fsclient.save (ref t) "branchlink/child" "kept" 27
  print "fspeer: right committed\n"
}
