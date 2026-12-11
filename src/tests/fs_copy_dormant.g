fn dormant service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs sys.fs.blobs
  let previous = fs.recover s (fs_client.id 85)
  if previous.status == fs.Ok then {
    fs_client.body s "parent" "keep"
    fs_client.body s "deep/child" ""
    fs_client.body s "shallow" "keep"
    print "fs: dormant alias edits reopened at their original IDs\n"
    return
  }
  let parent = fs_aliases.inspect s root.file "parent"
  assert blobs.same parent.info.kind "kind" && fs.hasblob parent.info
  var scoped = fs_namespace.delegated service parent.info.file
  let ownroot = fs.lookup scoped parent.info.file
  let ownchild = fs_moves.reader (ref scoped) "child"
  fs_copy.cp (ref scoped) ownchild ownroot "second" fs.COPY_SHALLOW 1
  fs_client.save (ref scoped) "second" "inside" 2
  let writer = fs_client.opened (ref scoped) "second" fs.EDIT_INFO (fs.any ())
  assert (fs.setinfo scoped writer (fs_aliases.kind "scoped.note")).status == fs.Ok
  fs_client.closeok (ref scoped) writer fs.SYNC 3
  let entry = fs_moves.reader (ref scoped) "second"
  assert (fs.delete scoped entry.file (fs_client.id 4)).status == fs.Ok
  drop scoped
  fs_copy.cp s parent root "deep" 0 78
  fs_client.body s "deep" "keep"
  fs_copy.cp s parent root "shallow" fs.COPY_SHALLOW 79
  fs_aliases.traverses s "shallow" root.info ""
  let clear = fs_aliases.metadata s "shallow" fs.EDIT_INFO fs.Alias { None } 80
  assert blobs.same clear.kind "kind" && blobs.same clear.descriptor parent.info.descriptor
  let typed = fs_aliases.metadata s "parent" fs.EDIT_INFO (fs_aliases.kind "changed") 81
  let active = try typed.alias
  assert active.file == 1
  let child = fs_moves.reader s "parent/child"
  assert (fs.delete s child.file (fs_client.id 83)).status == fs.Ok
  fs_aliases.traverses s "parent" root.info ""
  let final = fs_aliases.metadata s "parent" fs.EDIT_INFO fs.Alias { None } 85
  assert blobs.same final.kind "changed" && blobs.same final.descriptor typed.descriptor
  print "fs: deep copy retained dormant children and shallow copy activated its alias\n"
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  let admission, grant = fs.session (ref service)
  if admission == fs.Damaged then {
    print "fs: malformed v6 copy group refused at admission\n"
    return
  }
  assert admission == fs.Ok
  var s = try grant
  let root = fs.lookup s 1
  dormant (ref service) (ref s) root
}
