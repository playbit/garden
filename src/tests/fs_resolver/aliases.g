-- Add the independently granted target snapshot. Its numeric File ID
-- deliberately matches the local payload file.
fn cases = {
  use sys.fs.resolver.index sys.fs.resolver
  reset ()
  let e = edit 0 1 "Owner"
  var b = buffer resolver.Fact
  push b (birth e 2 1 "gate" "own")
  push b (birth e 3 1 "target" "payload")
  push b (birth e 4 1 "second" "")
  push b (birth e 5 1 "external" "")
  push b (birth e 6 1 "loop" "")
  push b (birth e 7 1 "missing" "")
  assert resolver.receive log facts e b
  checkout 1
  let a = edit 1 1 "Owner"
  var refs = buffer resolver.Fact
  push refs (try setalias a 2 1 3)
  push refs (try setalias a 4 1 2)
  push refs (try setalias a 5 9 3)
  push refs (try setalias a 6 1 6)
  push refs (try setalias a 7 1 77)
  assert resolver.receive log facts a refs
  let child = edit 1 2 "Anne"
  submit child (birth child 8 2 "child" "child")
  assert permutations () == 6
  assert !(get 2).active && (get 2).fields.alias.target.id == 3
  let d = edit 7 2 "Anne"
  remove d 8
  assert permutations () == 24
  assert (get 2).active
  push rows resolver.Row { file = resolver.File { 9, 1 } }
  push rows resolver.Row { file = resolver.File { 9, 3 }, parent = 1, fields = resolver.Fields { body = resolver.Value { bytes = "other" } } }
  var bindings = index.rebuild rows
  var scopes = buffer resolver.File
  push scopes (file 1)
  var external = index.refs rows bindings scopes "other"
  assert external.len == 0
  push scopes resolver.File { 9, 3 }
  external = index.refs rows bindings scopes "other"
  assert external.len == 2 && index.contains external (file 5) && index.contains external resolver.File { 9, 3 }
  var local = index.refs rows bindings scopes "payload"
  assert local.len == 3 && index.contains local (file 2) && index.contains local (file 4) && index.contains local (file 3)
  scopes = buffer resolver.File
  push scopes (file 3)
  push scopes (file 4)
  local = index.refs rows bindings scopes "payload"
  assert local.len == 1 && index.contains local (file 3)
  var dormant = index.refs rows bindings scopes "own"
  assert dormant.len == 0
  print "fs_resolver: scoped aliases and indexes passed\n"
}
