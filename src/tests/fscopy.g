fn cp s ref std.fs.Session, source std.fs.Result, dest std.fs.Result, name str, mode int, n u64 -> std.fs.FileInfo = {
  let r = std.fs.copyat s source dest name mode (fsclient.id n)
  assert r.status == std.fs.Ok
  r.info
}

fn fresh s ref std.fs.Session, path str, original std.fs.FileInfo, body str -> std.fs.FileInfo = {
  let r = fsmoves.reader s path
  assert r.info.file != original.file && sys.fs.blobs.same r.info.blob original.blob && sys.fs.blobs.same r.info.descriptor original.descriptor
  fsclient.reads s r.file body
  fsnamespace.release s r.file
  r.info
}

fn link s ref std.fs.Session, parent std.fs.Token, name str, dest std.fs.FileInfo = {
  let entry = fsaliases.inspect s parent name
  let target = try entry.info.alias
  assert target.file == dest.file && sys.fs.blobs.same target.filesystem dest.filesystem
  fsnamespace.release s entry.file
}

fn local service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs sys.fs.blobs
  let album = fsclient.save s "album" "parent" 1
  let song = fsclient.save s "album/z" "track" 2
  let z = fsmoves.reader s "album/z"
  let twin = cp s z root "album/twin" fs.COPY_SHALLOW 3
  fsnamespace.release s z.file
  let zero = fsclient.save s "album/dir/empty" "" 4
  let outside = fsclient.save s "outside" "private" 5
  let own = fsclient.save s "album/b" "saved" 6
  let typed = fsaliases.metadata s "album/b" fs.EDIT_INFO (fsaliases.kind "source.note") 7
  let b = fsaliases.metadata s "album/b" fs.EDIT_INFO (fsaliases.target song) 8
  let a = fsaliases.metadata s "album/a" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target b) 9
  let far = fsaliases.metadata s "album/far" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target outside) 10
  let source = fsmoves.reader s "album"
  let newer = fsclient.save s "album/z" "new" 11
  let later = fsclient.save s "album/late" "late" 12
  let top = cp s source root "copy" 0 13
  assert top.file != album.file && blobs.same top.descriptor album.descriptor
  let directory = fsmoves.reader s "copy"
  let cz = fresh s "copy/z" song "track"
  let ct = fresh s "copy/twin" twin "track"
  assert ct.file != cz.file
  let folder = fsmoves.reader s "copy/dir"
  assert !fs.hasblob folder.info
  fsnamespace.release s folder.file
  let empty = fresh s "copy/dir/empty" zero ""
  assert fs.hasblob empty
  fsmoves.missing s "copy/late"
  let cb = fsaliases.inspect s directory.file "b"
  assert cb.info.file != b.file
  link s directory.file "a" cb.info
  link s directory.file "b" cz
  link s directory.file "far" outside
  fsnamespace.release s cb.file
  var sub = fsnamespace.delegated service top.file
  let ca = fsaliases.inspect (ref sub) (fs.any ()) "a"
  fsrefs.members (ref sub) cz.blob cz.file ct.file cb.info.file ca.info.file
  fsnamespace.release (ref sub) ca.file
  let cleared = fsaliases.metadata s "copy/b" fs.EDIT_INFO fs.Alias { None } 14
  fsclient.body s "copy/b" "saved"
  assert blobs.same cleared.kind typed.kind && blobs.same cleared.descriptor own.descriptor
  fsrefs.members (ref sub) cz.blob cz.file ct.file 0 0
  let edit = fsclient.save s "copy/z" "replacement" 15
  fsclient.body s "album/z" "new"
  fsclient.body s "album/twin" "track"
  fsrefs.members (ref sub) cz.blob ct.file 0 0 0
  drop sub
  let nested = cp s source root "album/nested" fs.EXCLUSIVE 16
  fsmoves.missing s "album/nested/nested"
  fsmoves.missing s "album/nested/late"
  let shallow = cp s source root "shallow" (fs.COPY_SHALLOW + fs.EXCLUSIVE) 17
  let only = fsmoves.reader s "shallow"
  let children = fsmoves.listing s only.file
  fsmoves.end s children
  let replaced = cp s source root "shallow" fs.COPY_SHALLOW 18
  assert replaced.file != shallow.file && (fs.lookup s shallow.file).status == fs.Missing
  fsclient.reads s only.file "parent"
  fsnamespace.release s only.file
  assert (fs.copyat s source root "shallow" fs.EXCLUSIVE (fsclient.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "album" 0 (fsclient.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "copy" 0 (fsclient.id 19)).status == fs.Occupied
  assert (fs.copyat s source root "unknown/leaf" 0 (fsclient.id 19)).status == fs.Missing
  assert (fs.copyat s source root "bad" fs.READ (fsclient.id 19)).status == fs.Invalid
  assert (fs.recover s (fsclient.id 19)).status == fs.Missing
  fsnamespace.release s directory.file
  fsnamespace.release s source.file
}

fn isolated service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result = {
  use std.fs
  let family = fsclient.save s "grant" "scope" 20
  let child = fsclient.save s "grant/file" "kid" 21
  let other = fsclient.save s "elsewhere" "" 22
  let bound = fsaliases.metadata s "grant/out" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target other) 23
  var sub = fsnamespace.delegated service family.file
  let granted = fs.lookup sub family.file
  let named = fsaliases.inspect (ref sub) granted.file "out"
  let alias = cp (ref sub) named granted "dup" fs.COPY_SHALLOW 24
  let keep = try alias.alias
  assert keep.file == other.file && (fs.info sub named.file).status == fs.Denied
  let file = fsmoves.reader s "grant/file"
  let moved = fs.move s file root "out" 0 (fsclient.id 25)
  assert moved.status == fs.Ok
  let refused = fs.copyat sub granted granted "deep" 0 (fsclient.id 26)
  assert refused.status == fs.Denied && (fs.recover sub (fsclient.id 26)).status == fs.Missing
  let one = cp (ref sub) granted granted "one" fs.COPY_SHALLOW 27
  fsmoves.missing (ref sub) "deep"
  fsnamespace.release s file.file
  let target = fsmoves.reader s "elsewhere"
  assert (fs.delete s target.file (fsclient.id 28)).status == fs.Ok
  fsnamespace.release s target.file
  let dangling = cp (ref sub) named granted "dangling" 0 29
  assert (fs.open sub "dangling" fs.READ (fs.any ())).status == fs.DanglingAlias
  let cycle = fsaliases.metadata (ref sub) "out" fs.EDIT_INFO (fsaliases.target dangling) 30
  let round = fsaliases.metadata (ref sub) "dangling" fs.EDIT_INFO (fsaliases.target cycle) 31
  let current = fs.lookup sub family.file
  let copied = cp (ref sub) current granted "cycle" fs.EXCLUSIVE 32
  assert (fs.open sub "cycle/out" fs.READ (fs.any ())).status == fs.AliasLoop
}

fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fsclient.connected (ref service)
  let root = fs.lookup s 1
  let again = fs.recover s (fsclient.id 13)
  if again.status == fs.Missing then {
    local (ref service) (ref s) root
    isolated (ref service) (ref s) root
    print "fs: deep and shallow copies, snapshot, grants, aliases and backlinks verified\n"
    return
  }
  assert again.status == fs.Ok
  fsmoves.check (ref s) "copy" again.info "parent"
  fsclient.body (ref s) "copy/z" "replacement"
  fsclient.body (ref s) "copy/b" "saved"
  fsmoves.missing (ref s) "copy/late"
  let source = fsmoves.reader (ref s) "album"
  let failed = fs.copyat s source root "partial" 0 (fsclient.id 40)
  assert failed.status == fs.Full && (fs.recover s (fsclient.id 40)).status == fs.Missing
  fsmoves.missing (ref s) "partial"
  let retry = fs.copyat s source root "else" 0 (fsclient.id 13)
  assert retry.status == fs.Ok && retry.info.file == again.info.file
  fsmoves.missing (ref s) "else"
  print "fs: complete copied generation, receipts and capacity refusal verified after reboot\n"
}
