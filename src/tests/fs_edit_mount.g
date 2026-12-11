-- Seed the shared prefix through std.fs, then check admission of each copy.
fn main = {
  use std.fs
  let attach, _ = endpoint fs.Attach
  var root = fs.Root { attach }
  let status, admitted = fs.session (ref root)
  if status == fs.Damaged then {
    print "fs: invalid edit refused at admission\n"
    return
  }
  assert status == fs.Ok
  var s = try admitted
  let first = fs.recover s (fs_client.id 1)
  if first.status == fs.Missing then {
    let item = fs_client.save (ref s) "scope/item" "body" 1
    assert item.file == 7001
    print "fs: v4 fixture prefix committed\n"
    return
  }
  assert first.status == fs.Ok
  let moved = fs_atomic.saved (ref s) 2
  assert fs_moves.samebody moved first.info && moved.revision.serial == 2
  if moved.kind.len > 0 then {
    assert sys.fs.blobs.same moved.kind "note"
    fs_moves.check (ref s) "scope/item" moved "body"
    print "fs: valid v5 type edit admitted\n"
    return
  }
  fs_moves.check (ref s) "b" moved "body"
  fs_moves.missing (ref s) "scope/item"
  print "fs: valid v4 edit admitted\n"
}
