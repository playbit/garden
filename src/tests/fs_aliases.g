fn reference info std.fs.FileInfo -> std.fs.FileRef = std.fs.FileRef { info.filesystem, info.file }

fn metadata s ref std.fs.Session, name str, mode int, patch std.fs.Patch, request u64 -> std.fs.FileInfo = {
  use std.fs
  let f = fs_client.opened s name mode (fs.any ())
  assert (fs.setinfo s f patch).status == fs.Ok
  fs_client.closeok s f fs.SYNC request
}

fn kind text str -> std.fs.Patch = {
  var bytes = buffer 255 byte
  for b in text { push bytes b }
  std.fs.Kind { bytes }
}

fn target info std.fs.FileInfo -> std.fs.Patch = std.fs.Alias { Some (reference info) }

fn traverses s ref std.fs.Session, name str, want std.fs.FileInfo, body str = {
  let r = fs_moves.reader s name
  let f = std.fs.info s r.file
  assert f.status == std.fs.Ok && fs_moves.samebody f.info want
  let to = try f.info.alias
  assert to.file == want.file && sys.fs.blobs.same to.filesystem want.filesystem
  fs_client.reads s r.file body
  fs_namespace.release s r.file
}

fn inspect s ref std.fs.Session, parent std.fs.Token, name str -> std.fs.Result = {
  use std.fs
  let it = fs_moves.listing s parent
  loop {
    let e = fs.next s it
    assert e.status == fs.Ok
    if sys.fs.blobs.same e.data[0..e.count] name then {
      fs_namespace.release s it
      return fs.Result { e.status, e.file, e.info }
    }
    fs_namespace.release s e.file
  }
  fs.Result { status = fs.Missing }
}

fn pathandpins s ref std.fs.Session, root std.fs.Result, scope std.fs.FileInfo = {
  use std.fs sys.fs.blobs
  let bytes = fs_client.save s "team/target" "target" 2
  let saved = fs_client.save s "team/link" "dormant" 3
  let original = metadata s "team/link" fs.EDIT_INFO (kind "note") 4
  assert fs_moves.samebody original saved
  let link = metadata s "team/link" fs.EDIT_INFO (target bytes) 5
  assert link.file == saved.file
  let chain = metadata s "chain" (fs.WRITE + fs.EXCLUSIVE) (target link) 6
  assert !fs.hasblob chain
  traverses s "chain" bytes "target"
  let selected = fs_moves.reader s "chain"
  let pinned = fs_moves.listing s root.file
  let targethandle = fs_moves.reader s "team/target"
  let moved = fs.move s targethandle root "team/renamed" 0 (fs_client.id 7)
  assert moved.status == fs.Ok
  traverses s "chain" moved.info "target"
  let typed = metadata s "chain" fs.EDIT_INFO (kind "document") 8
  assert fs_moves.samebody typed moved.info && blobs.same typed.kind "document"
  let written = fs_client.save s "chain" "new" 9
  assert written.file == bytes.file && blobs.same written.kind "document"
  fs_client.body s "team/renamed" "new"
  let child = fs_client.save s "chain/child" "child" 10
  fs_moves.check s "team/renamed/child" child "child"
  let directory = fs_moves.reader s "chain"
  let ls = fs_moves.listing s directory.file
  fs_namespace.release s directory.file
  fs_moves.listed s ls "child" child
  fs_moves.end s ls
  let e = fs_namespace.entry s pinned "chain"
  let immediate = try e.info.alias
  assert e.info.file == chain.file && immediate.file == link.file && !fs.hasblob e.info
  fs_client.reads s e.file "target"
  fs_client.reads s selected.file "target"
  fs_namespace.release s pinned
  fs_namespace.release s e.file
  fs_namespace.release s selected.file
  fs_namespace.release s targethandle.file
  let pending = fs_client.opened s "chain" fs.WRITE (fs.any ())
  let deep = fs_client.opened s "chain/new-child" fs.WRITE (fs.any ())
  metadata s "chain" fs.EDIT_INFO (target bytes) 11
  metadata s "chain" fs.EDIT_INFO (target link) 12
  assert (fs.close s pending fs.SYNC (fs_client.id 13)).status == fs.Conflict
  assert (fs.close s deep fs.SYNC (fs_client.id 13)).status == fs.Conflict
  let p = fs_client.opened s "chain" fs.EDIT_INFO (fs.any ())
  assert (fs.setinfo s p fs.Alias { None }).status == fs.Ok
  assert (fs.close s p fs.DISCARD (fs_client.noid ())).status == fs.Ok
  traverses s "chain" written "new"
  let clear = metadata s "team/link" fs.EDIT_INFO fs.Alias { None } 14
  assert fs_moves.samebody clear original && blobs.same clear.kind "note"
  traverses s "chain" clear "dormant"
  let noop = metadata s "team/link" fs.EDIT_INFO (kind "note") 15
  assert fs.same noop.revision clear.revision
  let unchanged = fs_client.opened s "team/renamed" fs.EDIT_INFO (fs.any ())
  assert (fs.setinfo s unchanged (target scope)).status == fs.Occupied
  assert (fs.close s unchanged fs.DISCARD (fs_client.noid ())).status == fs.Ok
  let childlink = metadata s "temporary" (fs.WRITE + fs.EXCLUSIVE) (target written) 16
  let alias = fs_moves.reader s "temporary"
  assert (fs.delete s alias.file (fs_client.id 17)).info.file == childlink.file
  fs_namespace.release s alias.file
  fs_moves.check s "team/renamed/child" child "child"
  print "fs: alias chains, target writes, pinned views and physical deletes verified\n"
}

fn errors service ref std.fs.Root, s ref std.fs.Session, root std.fs.Result, team std.fs.FileInfo = {
  use std.fs
  let out = fs_client.save s "outside" "private" 18
  metadata s "team/link" fs.EDIT_INFO (target out) 19
  var narrow = fs_namespace.delegated service team.file
  assert (fs.open narrow "link" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.open narrow "link/private" fs.WRITE (fs.any ())).status == fs.Denied
  let physical = inspect (ref narrow) (fs.any ()) "link"
  assert (fs.info narrow physical.file).status == fs.Denied
  assert (fs.list narrow physical.file).status == fs.Denied
  fs_namespace.release (ref narrow) physical.file
  let p = fs_client.opened (ref narrow) "link" fs.EDIT_INFO (fs.any ())
  assert (fs.setinfo narrow p (target out)).status == fs.Denied
  assert (fs.setinfo narrow p (kind "forbidden")).status == fs.Denied
  assert (fs.setinfo narrow p fs.Alias { None }).status == fs.Ok
  let cleared = fs_client.closeok (ref narrow) p fs.SYNC 20
  fs_client.body (ref narrow) "link" "dormant"
  metadata s "team/link" fs.EDIT_INFO (target team) 21
  let staging = fs_client.opened (ref narrow) "link/link" fs.WRITE (fs.any ())
  metadata s "team/link" fs.EDIT_INFO (target out) 22
  assert (fs.close narrow staging fs.SYNC (fs_client.id 23)).status == fs.Conflict
  let dest = fs_moves.reader s "outside"
  assert (fs.delete s dest.file (fs_client.id 24)).status == fs.Ok
  fs_namespace.release s dest.file
  assert (fs.open s "team/link" fs.READ (fs.any ())).status == fs.DanglingAlias
  let recovered = metadata s "team/link" fs.EDIT_INFO fs.Alias { None } 25
  assert fs_moves.samebody recovered cleared
  let c = inspect s root.file "chain"
  metadata s "team/link" fs.EDIT_INFO (target c.info) 26
  assert (fs.open s "chain" fs.READ (fs.any ())).status == fs.AliasLoop
  assert (fs.open s "chain/missing" fs.WRITE (fs.any ())).status == fs.AliasLoop
  fs_namespace.release s c.file
  let final = metadata s "chain" fs.EDIT_INFO fs.Alias { None } 27
  assert !fs.hasblob final
  traverses s "team/link" final ""
  let body = fs_client.opened s "mix" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fs_client.put s body 0 "body"
  assert (fs.setinfo s body (target final)).status == fs.Invalid
  assert (fs.close s body fs.DISCARD (fs_client.noid ())).status == fs.Ok
  let alias = fs_client.opened s "mix" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  assert (fs.setinfo s alias (target final)).status == fs.Ok
  let denied, n = fs.write s alias 0 "data"
  assert denied == fs.Invalid && n == 0
  assert (fs.close s alias fs.DISCARD (fs_client.noid ())).status == fs.Ok
  fs_moves.missing s "mix"
  print "fs: scoped, dangling and looping aliases verified\n"
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var s = fs_client.connected (ref service)
  let root = fs.lookup s 1
  assert root.status == fs.Ok
  let before = fs.recover s (fs_client.id 27)
  if before.status == fs.Ok then {
    traverses (ref s) "team/link" before.info ""
    let physical = fs_atomic.saved (ref s) 26
    let to = try physical.alias
    assert to.file == before.info.file && sys.fs.blobs.same physical.kind "note"
    let written = fs_atomic.saved (ref s) 9
    assert sys.fs.blobs.same written.kind "document"
    fs_client.body (ref s) "team/renamed" "new"
    let noop = fs_atomic.saved (ref s) 15
    let prior = fs_atomic.saved (ref s) 14
    assert fs.same noop.revision prior.revision
    print "fs: alias fields, old descriptors and metadata receipts reopened\n"
    return
  }
  assert before.status == fs.Missing
  let team = fs_client.save (ref s) "team" "team" 1
  pathandpins (ref s) root team
  errors (ref service) (ref s) root team
}
