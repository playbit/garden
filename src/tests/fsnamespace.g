-- Exercise the public API through a root grant and a delegated guest session.
fn release s ref std.fs.Session, f std.fs.Token = {
  assert (std.fs.close s f 0 std.fs.RequestId { }).status == std.fs.Ok
}

fn entry s ref std.fs.Session, list std.fs.Token, name str -> std.fs.Result = {
  var r = std.fs.next s list
  assert r.status == std.fs.Ok && sys.fs.blobs.same r.data[0..r.count] name
  std.fs.result r
}

fn delegated root ref std.fs.Root, file int -> std.fs.Session = {
  let status, session = std.fs.subtree root file
  assert status == std.fs.Ok
  try session
}

fn limited grant std.fs.Session, outside int, file int, done wchan bool = {
  use std.fs
  var s = grant
  let r = fs.open s "art/shaders/gradient.wgsl" fs.READ (fs.any ())
  assert r.status == fs.Ok && r.info.file == file
  let same = fs.lookup s file
  assert same.status == fs.Ok && fs.same same.info.revision r.info.revision
  fsclient.reads (ref s) same.file "first"
  let saved = fs.recover s (fsclient.id 3)
  assert saved.status == fs.Ok && saved.info.file == file && fs.same saved.info.revision r.info.revision
  assert (fs.lookup s outside).status == fs.Missing
  assert (fs.lookup s 1).status == fs.Missing
  assert (fs.recover s (fsclient.id 1)).status == fs.Missing
  assert (fs.open s "../outside" fs.READ (fs.any ())).status == fs.Invalid
  try send done true
}

fn invalid s ref std.fs.Session, path str = {
  use std.fs
  assert (fs.open s path fs.WRITE (fs.any ())).status == fs.Invalid
}

-- Fifteen 255-byte components, one 254-byte component and a one-byte leaf.
-- Walk beyond 4096 total bytes using a new handle as the supplied parent.
fn boundaries s ref std.fs.Session = {
  use std.fs
  let standalone = fs.call s fs.Request { op = fs.PATH_PREFIX }
  assert standalone.status == fs.Invalid
  var path = arr 4097 byte
  for i in 0..path.len { path[i] = if i % 256 == 255 && i < 4095 then 47 else 97 }
  path[4094] = 47
  invalid s path[0..4097]
  let leaf = fsclient.save s path[0..4096] "limit" 7
  let found = fs.open s path[0..4096] fs.READ (fs.any ())
  assert found.status == fs.Ok && found.info.file == leaf.file
  let deep = fs.openat s found.file "child" fs.WRITE (fs.any ())
  assert deep.status == fs.Ok
  let deeper = fsclient.closeok s deep.file fs.SYNC 8
  assert deeper.file != leaf.file
  let parent = fs.lookup s 1
  let source = fs.lookup s deeper.file
  path[4095] = 99
  let moved = fs.move s source parent path[0..4096] fs.EXCLUSIVE (fsclient.id 10)
  assert moved.status == fs.Ok && moved.info.file == deeper.file
  let newpath = fs.open s path[0..4096] fs.READ (fs.any ())
  assert newpath.status == fs.Ok && newpath.info.file == deeper.file
  assert (fs.openat s found.file "child" fs.READ (fs.any ())).status == fs.Missing
  release s newpath.file
  release s parent.file
  release s source.file
  release s found.file
  for i in 0..256 { path[i] = 98 }
  invalid s path[0..256]
  invalid s ""
  invalid s "/a"
  invalid s "a/"
  invalid s "x//z"
  invalid s "missing/."
  invalid s "missing/../x"
  invalid s "a\0b"
  path[0] = 255
  invalid s path[0..1]
}

-- A listing pins both the names and the selected revisions.
-- An entry consumes its own handle. Refusing it must leave the iterator
-- positioned at the same child.
fn pressure s ref std.fs.Session, parent std.fs.Token = {
  use std.fs
  let iterator = fs.list s parent
  assert iterator.status == fs.Ok
  var held = buffer 16 fs.Token
  loop {
    let r = fs.list s parent
    if r.status == fs.Full then break
    assert r.status == fs.Ok
    push held r.file
  }
  let full = fs.next s iterator.file
  assert full.status == fs.Full
  for h in held { release s h }
  let first = entry s iterator.file "art"
  release s first.file
  release s iterator.file
}

fn run root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let folder = fsclient.save s "work" "folder" 2
  let outside = fsclient.save s "outside" "private" 1
  var work = delegated root folder.file
  var other = delegated root outside.file
  let pending = fsclient.opened (ref other) "peer" fs.WRITE (fs.any ())
  let parent = fsclient.opened s "work" fs.READ (fs.any ())
  let before = fs.list s parent
  assert before.status == fs.Ok
  let path = "art/shaders/gradient.wgsl"
  let staged = fs.openat s parent path fs.WRITE (fs.any ())
  assert staged.status == fs.Ok
  assert (fs.close s staged.file fs.DISCARD fs.RequestId { }).status == fs.Ok
  assert (fs.openat s parent "art" fs.READ (fs.any ())).status == fs.Missing
  let writer = fs.open (ref work) path fs.WRITE (fs.any ())
  assert writer.status == fs.Ok
  fsclient.put (ref work) writer.file 0 "first"
  let competing = fs.openat s parent "art/other" fs.WRITE (fs.any ())
  assert competing.status == fs.Ok
  assert (fs.openat s parent "art" fs.READ (fs.any ())).status == fs.Missing
  let published = fsclient.closeok (ref work) writer.file fs.SYNC 3
  assert (fs.recover other (fsclient.id 3)).status == fs.Missing
  let peer = fsclient.closeok (ref other) pending fs.SYNC 3
  assert peer.file != published.file
  let peersaved = fs.recover other (fsclient.id 3)
  assert peersaved.status == fs.Ok && fs.same peersaved.info.revision peer.revision
  drop other
  drop work
  assert (fs.close s competing.file 0 (fsclient.id 4)).status == fs.Conflict
  let endbefore = fs.next s before.file
  assert endbefore.status == fs.End
  release s before.file
  let session = delegated root folder.file
  let tx, rx = channel bool 1
  let guest = try spawn limited session outside.file published.file tx
  assert try recv rx
  fsclient.reads s parent "folder"
  let art = fs.openat s parent "art" fs.READ (fs.any ())
  assert art.status == fs.Ok && !fs.hasblob art.info
  fsclient.reads s art.file ""
  let empty = fs.mapping s art.file
  assert empty.status == fs.Missing
  release s art.file
  let old = fs.list s parent
  assert old.status == fs.Ok
  let changed = fsclient.save s "work/art" "album" 4
  assert changed.file == art.info.file
  let composed = fsclient.save s "work/é" "" 5
  let separate = fsclient.save s "work/é" "" 6
  assert separate.file != composed.file && fs.hasblob composed
  let formerly = entry s old.file "art"
  assert formerly.info.file == changed.file && !fs.hasblob formerly.info
  fsclient.reads s formerly.file ""
  release s formerly.file
  let endold = fs.next s old.file
  assert endold.status == fs.End
  release s old.file
  let fresh = fs.list s parent
  assert fresh.status == fs.Ok
  let a = entry s fresh.file "art"
  fsclient.reads s a.file "album"
  let sub = fs.openat s a.file "shaders/gradient.wgsl" fs.READ (fs.any ())
  assert sub.status == fs.Ok && sub.info.file == published.file
  release s sub.file
  release s a.file
  let b = entry s fresh.file "é"
  release s b.file
  let c = entry s fresh.file "é"
  release s c.file
  let endfresh = fs.next s fresh.file
  assert endfresh.status == fs.End
  release s fresh.file
  pressure s parent
  release s parent
  boundaries s
  print "fs: discarded ancestors, scoped path and ID, pinned sorted listing and path bounds verified\n"
}

fn main = {
  use std.fs
  let channelroot, unused = endpoint fs.Attach
  var root = fs.Root { channelroot }
  var s = fsclient.connected (ref root)
  let folder = fs.recover (ref s) (fsclient.id 2)
  if folder.status == fs.Missing then run (ref root) (ref s) else {
    assert folder.status == fs.Ok && (fs.recover (ref s) (fsclient.id 3)).status == fs.Missing
    var work = delegated (ref root) folder.info.file
    let old = fs.recover (ref work) (fsclient.id 3)
    assert old.status == fs.Ok
    let outside = fs.open (ref s) "outside" fs.READ (fs.any ())
    assert outside.status == fs.Ok
    var other = delegated (ref root) outside.info.file
    let peer = fs.open (ref other) "peer" fs.READ (fs.any ())
    let peersaved = fs.recover (ref other) (fsclient.id 3)
    assert peer.status == fs.Ok && peersaved.status == fs.Ok && peer.info.file != old.info.file
    assert peersaved.info.file == peer.info.file && fs.same peersaved.info.revision peer.info.revision
    let path = fs.open (ref s) "work/art/shaders/gradient.wgsl" fs.READ (fs.any ())
    assert path.status == fs.Ok && path.info.file == old.info.file
    let byid = fs.lookup (ref s) old.info.file
    assert byid.status == fs.Ok && fs.same byid.info.revision old.info.revision
    fsclient.reads (ref s) byid.file "first"
    let stage = fs.open (ref s) "no/room" fs.WRITE (fs.any ())
    assert stage.status == fs.Ok
    assert (fs.close (ref s) stage.file fs.SYNC (fsclient.id 9)).status == fs.Full
    assert (fs.open (ref s) "no" fs.READ (fs.any ())).status == fs.Missing
    assert (fs.recover (ref s) (fsclient.id 9)).status == fs.Missing
    print "fs: nested publication reopened by path and ID, exhausted range left no prefix\n"
  }
}
