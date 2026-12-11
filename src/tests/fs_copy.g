fn cp s ref std.fs.Session, source std.fs.Result, dest std.fs.Result, name str, mode int, n u64 -> std.fs.FileInfo = {
  let r = std.fs.copyat s source dest name mode (fs_client.id n)
  assert r.status == std.fs.Ok
  r.info
}

fn fresh s ref std.fs.Session, path str, original std.fs.FileInfo, body str -> std.fs.FileInfo = {
  let r = fs_moves.reader s path
  assert r.info.file != original.file && sys.fs.blobs.same r.info.blob original.blob && sys.fs.blobs.same r.info.descriptor original.descriptor
  fs_client.reads s r.file body
  fs_namespace.release s r.file
  r.info
}

fn link s ref std.fs.Session, parent std.fs.Token, name str, dest std.fs.FileInfo = {
  let entry = fs_aliases.inspect s parent name
  let target = try entry.info.alias
  assert target.file == dest.file && sys.fs.blobs.same target.filesystem dest.filesystem
  fs_namespace.release s entry.file
}

fn local service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs sys.fs.blobs
  let album = fs_client.save s "album" "parent" 1
  let song = fs_client.save s "album/z" "track" 2
  let z = fs_moves.reader s "album/z"
  let twin = cp s z root "album/twin" fs.COPY_SHALLOW 3
  fs_namespace.release s z.file
  let zero = fs_client.save s "album/dir/empty" "" 4
  let outside = fs_client.save s "outside" "private" 5
  let own = fs_client.save s "album/b" "saved" 6
  let typed = fs_aliases.metadata s "album/b" fs.EDIT_INFO (fs_aliases.kind "source.note") 7
  let b = fs_aliases.metadata s "album/b" fs.EDIT_INFO (fs_aliases.target song) 8
  fs_aliases.metadata s "album/a" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target b) 9
  fs_aliases.metadata s "album/far" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target outside) 10
  let source = fs_moves.reader s "album"
  fs_client.save s "album/z" "new" 11
  fs_client.save s "album/late" "late" 12
  let top = cp s source root "copy" 0 13
  assert top.file != album.file && blobs.same top.descriptor album.descriptor
  let directory = fs_moves.reader s "copy"
  let cz = fresh s "copy/z" song "track"
  let ct = fresh s "copy/twin" twin "track"
  assert ct.file != cz.file
  let folder = fs_moves.reader s "copy/dir"
  assert !fs.hasblob folder.info
  fs_namespace.release s folder.file
  let empty = fresh s "copy/dir/empty" zero ""
  assert fs.hasblob empty
  fs_moves.missing s "copy/late"
  let cb = fs_aliases.inspect s directory.file "b"
  assert cb.info.file != b.file
  link s directory.file "a" cb.info
  link s directory.file "b" cz
  link s directory.file "far" outside
  fs_namespace.release s cb.file
  var sub = fs_namespace.delegated service top.file
  let ca = fs_aliases.inspect (ref sub) (fs.any ()) "a"
  fs_refs.members (ref sub) cz.blob cz.file ct.file cb.info.file ca.info.file
  fs_namespace.release (ref sub) ca.file
  let cleared = fs_aliases.metadata s "copy/b" fs.EDIT_INFO fs.Alias { None } 14
  fs_client.body s "copy/b" "saved"
  assert blobs.same cleared.kind typed.kind && blobs.same cleared.descriptor own.descriptor
  fs_refs.members (ref sub) cz.blob cz.file ct.file 0 0
  fs_client.save s "copy/z" "replacement" 15
  fs_client.body s "album/z" "new"
  fs_client.body s "album/twin" "track"
  fs_refs.members (ref sub) cz.blob ct.file 0 0 0
  drop sub
  cp s source root "album/nested" fs.EXCLUSIVE 16
  fs_moves.missing s "album/nested/nested"
  fs_moves.missing s "album/nested/late"
  let shallow = cp s source root "shallow" (fs.COPY_SHALLOW + fs.EXCLUSIVE) 17
  let only = fs_moves.reader s "shallow"
  let children = fs_moves.listing s only.file
  fs_moves.end s children
  let replaced = cp s source root "shallow" fs.COPY_SHALLOW 18
  assert replaced.file != shallow.file && (fs.lookup s shallow.file).status == fs.Missing
  fs_client.reads s only.file "parent"
  fs_namespace.release s only.file
  assert (fs.copyat s source root "shallow" fs.EXCLUSIVE (fs_client.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "album" 0 (fs_client.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "copy" 0 (fs_client.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "unknown/leaf" 0 (fs_client.id 19)).status == fs.Missing
  assert (fs.copyat s source root "bad" fs.READ (fs_client.id 19)).status == fs.Invalid
  assert (fs.recover s (fs_client.id 19)).status == fs.Missing
  fs_namespace.release s directory.file
  fs_namespace.release s source.file
}

fn isolated service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs
  let family = fs_client.save s "grant" "scope" 20
  fs_client.save s "grant/file" "kid" 21
  let other = fs_client.save s "elsewhere" "" 22
  fs_aliases.metadata s "grant/out" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target other) 23
  var sub = fs_namespace.delegated service family.file
  let granted = fs.lookup sub family.file
  let named = fs_aliases.inspect (ref sub) granted.file "out"
  let alias = cp (ref sub) named granted "dup" fs.COPY_SHALLOW 24
  let keep = try alias.alias
  assert keep.file == other.file && (fs.info sub named.file).status == fs.Denied
  let file = fs_moves.reader s "grant/file"
  let moved = fs.move s file root "out" 0 (fs_client.id 25)
  assert moved.status == fs.Ok
  let refused = fs.copyat sub granted granted "deep" 0 (fs_client.id 26)
  assert refused.status == fs.Denied && (fs.recover sub (fs_client.id 26)).status == fs.Missing
  cp (ref sub) granted granted "one" fs.COPY_SHALLOW 27
  fs_moves.missing (ref sub) "deep"
  fs_namespace.release s file.file
  let target = fs_moves.reader s "elsewhere"
  assert (fs.delete s target.file (fs_client.id 28)).status == fs.Ok
  fs_namespace.release s target.file
  let dangling = cp (ref sub) named granted "dangling" 0 29
  assert (fs.open sub "dangling" fs.READ (fs.any ())).status == fs.DanglingAlias
  let cycle = fs_aliases.metadata (ref sub) "out" fs.EDIT_INFO (fs_aliases.target dangling) 30
  fs_aliases.metadata (ref sub) "dangling" fs.EDIT_INFO (fs_aliases.target cycle) 31
  let current = fs.lookup sub family.file
  cp (ref sub) current granted "cycle" fs.EXCLUSIVE 32
  assert (fs.open sub "cycle/out" fs.READ (fs.any ())).status == fs.AliasLoop
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fs_client.connected (ref service)
  let root = fs.lookup s 1
  let again = fs.recover s (fs_client.id 13)
  if again.status == fs.Missing then {
    local (ref service) (ref s) root
    isolated (ref service) (ref s) root
    print "fs: deep and shallow copies, snapshot, grants, aliases and backlinks verified\n"
    return
  }
  assert again.status == fs.Ok
  fs_moves.check (ref s) "copy" again.info "parent"
  fs_client.body (ref s) "copy/z" "replacement"
  fs_client.body (ref s) "copy/b" "saved"
  fs_moves.missing (ref s) "copy/late"
  let source = fs_moves.reader (ref s) "album"
  let failed = fs.copyat s source root "partial" 0 (fs_client.id 40)
  assert failed.status == fs.Full && (fs.recover s (fs_client.id 40)).status == fs.Missing
  fs_moves.missing (ref s) "partial"
  let retry = fs.copyat s source root "else" 0 (fs_client.id 13)
  assert retry.status == fs.Ok && retry.info.file == again.info.file
  fs_moves.missing (ref s) "else"
  print "fs: complete copied generation, receipts and capacity refusal verified after reboot\n"
}
