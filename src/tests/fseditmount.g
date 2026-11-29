-- Seed the shared prefix through std.fs, then check admission of each copy.
fn main = {
  let attach, unused = endpoint std.fs.Attach
  var root = std.fs.Root { attach }
  let status, admitted = std.fs.session (ref root)
  if status == std.fs.Damaged then {
    print "fs: invalid v4 edit refused at admission\n"
    return
  }
  assert status == std.fs.Ok
  var s = try admitted
  let first = std.fs.recover s (fsclient.id 1)
  if first.status == std.fs.Missing then {
    let item = fsclient.save (ref s) "scope/item" "body" 1
    assert item.file == 7001 && item.revision.serial == 1
    print "fs: v4 fixture prefix committed\n"
    return
  }
  assert first.status == std.fs.Ok
  let moved = fsatomic.saved (ref s) 2
  assert fsmoves.samebody moved first.info && moved.revision.serial == 2
  fsmoves.check (ref s) "b" moved "body"
  fsmoves.missing (ref s) "scope/item"
  print "fs: valid v4 edit admitted\n"
}
