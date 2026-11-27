-- Add the independently granted target snapshot. Its numeric File ID
-- deliberately matches the local payload file.
fn cases = {
  reset ()
  let e = edit 0 1 "Owner"
  var b = buffer sys.fs.resolver.Fact
  push b (birth e 2 1 "gate" "own")
  push b (birth e 3 1 "target" "payload")
  push b (birth e 4 1 "second" "")
  push b (birth e 5 1 "external" "")
  push b (birth e 6 1 "loop" "")
  push b (birth e 7 1 "missing" "")
  assert sys.fs.resolver.receive log facts e b
  checkout 1
  let a = edit 1 1 "Owner"
  var refs = buffer sys.fs.resolver.Fact
  push refs (try setalias a 2 1 3)
  push refs (try setalias a 4 1 2)
  push refs (try setalias a 5 9 3)
  push refs (try setalias a 6 1 6)
  push refs (try setalias a 7 1 77)
  assert sys.fs.resolver.receive log facts a refs
  let child = edit 1 2 "Anne"
  submit child (birth child 8 2 "child" "child")
  assert permutations () == 6
  assert !(get 2).active && (get 2).fields.alias.target.id == 3
  let d = edit 7 2 "Anne"
  remove d 8
  assert permutations () == 24
  assert (get 2).active
  push rows sys.fs.resolver.Row { file = sys.fs.resolver.File { 9, 1 } }
  push rows sys.fs.resolver.Row { file = sys.fs.resolver.File { 9, 3 }, parent = 1, fields = sys.fs.resolver.Fields { body = sys.fs.resolver.Value { bytes = "other" } } }
  var bindings = sys.fs.resolver.index.rebuild rows
  var scopes = buffer sys.fs.resolver.File
  push scopes (file 1)
  var external = sys.fs.resolver.index.refs rows bindings scopes "other"
  assert external.len == 0
  push scopes sys.fs.resolver.File { 9, 3 }
  external = sys.fs.resolver.index.refs rows bindings scopes "other"
  assert external.len == 2 && sys.fs.resolver.index.contains external (file 5) && sys.fs.resolver.index.contains external sys.fs.resolver.File { 9, 3 }
  var local = sys.fs.resolver.index.refs rows bindings scopes "payload"
  assert local.len == 3 && sys.fs.resolver.index.contains local (file 2) && sys.fs.resolver.index.contains local (file 4) && sys.fs.resolver.index.contains local (file 3)
  scopes = buffer sys.fs.resolver.File
  push scopes (file 3)
  push scopes (file 4)
  local = sys.fs.resolver.index.refs rows bindings scopes "payload"
  assert local.len == 1 && sys.fs.resolver.index.contains local (file 3)
  var dormant = sys.fs.resolver.index.refs rows bindings scopes "own"
  assert dormant.len == 0
  print "fsresolver: scoped aliases and indexes passed\n"
}
