fn dormant service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs sys.fs.blobs
  let previous = fs.recover s (fsclient.id 85)
  if previous.status == fs.Ok then {
    fsclient.body s "parent" "updated"
    fsclient.body s "deep/child" ""
    fsclient.body s "shallow" "keep"
    print "fs: dormant alias edits reopened at their original IDs\n"
    return
  }
  let parent = fsaliases.inspect s root.file "parent"
  assert blobs.same parent.info.kind "kind" && fs.hasblob parent.info
  var scoped = fsnamespace.delegated service parent.info.file
  let ownroot = fs.lookup scoped parent.info.file
  let ownchild = fsmoves.reader (ref scoped) "child"
  let duplicate = fscopy.cp (ref scoped) ownchild ownroot "second" fs.COPY_SHALLOW 1
  let childbody = fsclient.save (ref scoped) "second" "inside" 2
  let writer = fsclient.opened (ref scoped) "second" fs.EDIT_INFO (fs.any ())
  assert (fs.setinfo scoped writer (fsaliases.kind "scoped.note")).status == fs.Ok
  let typedchild = fsclient.closeok (ref scoped) writer fs.SYNC 3
  let entry = fsmoves.reader (ref scoped) "second"
  assert (fs.delete scoped entry.file (fsclient.id 4)).status == fs.Ok
  drop scoped
  let deep = fscopy.cp s parent root "deep" 0 78
  fsclient.body s "deep" "keep"
  let one = fscopy.cp s parent root "shallow" fs.COPY_SHALLOW 79
  fsaliases.traverses s "shallow" root.info ""
  let clear = fsaliases.metadata s "shallow" fs.EDIT_INFO fs.Alias { None } 80
  assert blobs.same clear.kind "kind" && blobs.same clear.descriptor parent.info.descriptor
  let typed = fsaliases.metadata s "parent" fs.EDIT_INFO (fsaliases.kind "changed") 81
  let file = fs.FileRef { typed.filesystem, typed.file }
  let writerbyid = fs.writebyref s file typed.revision
  assert writerbyid.status == fs.Ok && writerbyid.info.file == typed.file
  fsclient.put s writerbyid.file 0 "updated"
  let saved = fsclient.closeok s writerbyid.file fs.SYNC_SAVE 82
  let active = try saved.alias
  assert active.file == 1
  let pending = fs.writebyref s file saved.revision
  assert pending.status == fs.Ok
  let child = fsmoves.reader s "parent/child"
  assert (fs.delete s child.file (fsclient.id 83)).status == fs.Ok
  assert (fs.close s pending.file fs.SYNC_SAVE (fsclient.id 84)).status == fs.Conflict
  fsaliases.traverses s "parent" root.info ""
  let redirected = fs.writebyref s file root.info.revision
  assert redirected.status == fs.Conflict
  let final = fsaliases.metadata s "parent" fs.EDIT_INFO fs.Alias { None } 85
  assert blobs.same final.kind "changed" && blobs.same final.descriptor saved.descriptor
  print "fs: deep copy retained dormant children and shallow copy activated its alias\n"
}

fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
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
