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
  var s = grant
  let r = std.fs.open s "art/shaders/gradient.wgsl" std.fs.READ (std.fs.any ())
  assert r.status == std.fs.Ok && r.info.file == file
  let same = std.fs.lookup s file
  assert same.status == std.fs.Ok && std.fs.same same.info.revision r.info.revision
  fsclient.reads (ref s) same.file "first"
  let saved = std.fs.recover s (fsclient.id 3)
  assert saved.status == std.fs.Ok && saved.info.file == file && std.fs.same saved.info.revision r.info.revision
  assert (std.fs.lookup s outside).status == std.fs.Missing
  assert (std.fs.lookup s 1).status == std.fs.Missing
  assert (std.fs.recover s (fsclient.id 1)).status == std.fs.Missing
  assert (std.fs.open s "../outside" std.fs.READ (std.fs.any ())).status == std.fs.Invalid
  try send done true
}

fn invalid s ref std.fs.Session, path str = {
  assert (std.fs.open s path std.fs.WRITE (std.fs.any ())).status == std.fs.Invalid
}

-- Fifteen 255-byte components, one 254-byte component and a one-byte leaf.
-- Walk beyond 4096 total bytes using a new handle as the supplied parent.
fn boundaries s ref std.fs.Session = {
  let standalone = std.fs.call s std.fs.Request { op = std.fs.PATH_PREFIX }
  assert standalone.status == std.fs.Invalid
  var path = arr 4097 byte
  for i in 0..path.len { path[i] = if i % 256 == 255 && i < 4095 then 47 else 97 }
  path[4094] = 47
  invalid s path[0..4097]
  let leaf = fsclient.save s path[0..4096] "limit" 7
  let found = std.fs.open s path[0..4096] std.fs.READ (std.fs.any ())
  assert found.status == std.fs.Ok && found.info.file == leaf.file
  let deep = std.fs.openat s found.file "child" std.fs.WRITE (std.fs.any ())
  assert deep.status == std.fs.Ok
  let deeper = fsclient.closeok s deep.file std.fs.SYNC 8
  assert deeper.file != leaf.file
  let parent = std.fs.lookup s 1
  let source = std.fs.lookup s deeper.file
  path[4095] = 99
  let moved = std.fs.move s source parent path[0..4096] std.fs.EXCLUSIVE (fsclient.id 10)
  assert moved.status == std.fs.Ok && moved.info.file == deeper.file
  let newpath = std.fs.open s path[0..4096] std.fs.READ (std.fs.any ())
  assert newpath.status == std.fs.Ok && newpath.info.file == deeper.file
  assert (std.fs.openat s found.file "child" std.fs.READ (std.fs.any ())).status == std.fs.Missing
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
  let iterator = std.fs.list s parent
  assert iterator.status == std.fs.Ok
  var held = buffer 16 std.fs.Token
  loop {
    let r = std.fs.list s parent
    if r.status == std.fs.Full then break
    assert r.status == std.fs.Ok
    push held r.file
  }
  let full = std.fs.next s iterator.file
  assert full.status == std.fs.Full
  for h in held { release s h }
  let first = entry s iterator.file "art"
  release s first.file
  release s iterator.file
}

fn run root ref std.fs.Root, s ref std.fs.Session = {
  let folder = fsclient.save s "work" "folder" 2
  let outside = fsclient.save s "outside" "private" 1
  var work = delegated root folder.file
  var other = delegated root outside.file
  let pending = fsclient.opened (ref other) "peer" std.fs.WRITE (std.fs.any ())
  let parent = fsclient.opened s "work" std.fs.READ (std.fs.any ())
  let before = std.fs.list s parent
  assert before.status == std.fs.Ok
  let path = "art/shaders/gradient.wgsl"
  let staged = std.fs.openat s parent path std.fs.WRITE (std.fs.any ())
  assert staged.status == std.fs.Ok
  assert (std.fs.close s staged.file std.fs.DISCARD std.fs.RequestId { }).status == std.fs.Ok
  assert (std.fs.openat s parent "art" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  let writer = std.fs.open (ref work) path std.fs.WRITE (std.fs.any ())
  assert writer.status == std.fs.Ok
  fsclient.put (ref work) writer.file 0 "first"
  let competing = std.fs.openat s parent "art/other" std.fs.WRITE (std.fs.any ())
  assert competing.status == std.fs.Ok
  assert (std.fs.openat s parent "art" std.fs.READ (std.fs.any ())).status == std.fs.Missing
  let published = fsclient.closeok (ref work) writer.file std.fs.SYNC 3
  assert (std.fs.recover other (fsclient.id 3)).status == std.fs.Missing
  let peer = fsclient.closeok (ref other) pending std.fs.SYNC 3
  assert peer.file != published.file
  let peersaved = std.fs.recover other (fsclient.id 3)
  assert peersaved.status == std.fs.Ok && std.fs.same peersaved.info.revision peer.revision
  drop other
  drop work
  assert (std.fs.close s competing.file 0 (fsclient.id 4)).status == std.fs.Conflict
  let endbefore = std.fs.next s before.file
  assert endbefore.status == std.fs.End
  release s before.file
  let session = delegated root folder.file
  let tx, rx = channel bool 1
  let guest = try spawn limited session outside.file published.file tx
  assert try recv rx
  fsclient.reads s parent "folder"
  let art = std.fs.openat s parent "art" std.fs.READ (std.fs.any ())
  assert art.status == std.fs.Ok && !std.fs.hasblob art.info
  fsclient.reads s art.file ""
  let empty = std.fs.mapping s art.file
  assert empty.status == std.fs.Missing
  release s art.file
  let old = std.fs.list s parent
  assert old.status == std.fs.Ok
  let changed = fsclient.save s "work/art" "album" 4
  assert changed.file == art.info.file
  let composed = fsclient.save s "work/é" "" 5
  let separate = fsclient.save s "work/é" "" 6
  assert separate.file != composed.file && std.fs.hasblob composed
  let formerly = entry s old.file "art"
  assert formerly.info.file == changed.file && !std.fs.hasblob formerly.info
  fsclient.reads s formerly.file ""
  release s formerly.file
  let endold = std.fs.next s old.file
  assert endold.status == std.fs.End
  release s old.file
  let fresh = std.fs.list s parent
  assert fresh.status == std.fs.Ok
  let a = entry s fresh.file "art"
  fsclient.reads s a.file "album"
  let sub = std.fs.openat s a.file "shaders/gradient.wgsl" std.fs.READ (std.fs.any ())
  assert sub.status == std.fs.Ok && sub.info.file == published.file
  release s sub.file
  release s a.file
  let b = entry s fresh.file "é"
  release s b.file
  let c = entry s fresh.file "é"
  release s c.file
  let endfresh = std.fs.next s fresh.file
  assert endfresh.status == std.fs.End
  release s fresh.file
  pressure s parent
  release s parent
  boundaries s
  print "fs: discarded ancestors, scoped path and ID, pinned sorted listing and path bounds verified\n"
}

fn main = {
  let channelroot, unused = endpoint std.fs.Attach
  var root = std.fs.Root { channelroot }
  var s = fsclient.connected (ref root)
  let folder = std.fs.recover (ref s) (fsclient.id 2)
  if folder.status == std.fs.Missing then run (ref root) (ref s) else {
    assert folder.status == std.fs.Ok && (std.fs.recover (ref s) (fsclient.id 3)).status == std.fs.Missing
    var work = delegated (ref root) folder.info.file
    let old = std.fs.recover (ref work) (fsclient.id 3)
    assert old.status == std.fs.Ok
    let outside = std.fs.open (ref s) "outside" std.fs.READ (std.fs.any ())
    assert outside.status == std.fs.Ok
    var other = delegated (ref root) outside.info.file
    let peer = std.fs.open (ref other) "peer" std.fs.READ (std.fs.any ())
    let peersaved = std.fs.recover (ref other) (fsclient.id 3)
    assert peer.status == std.fs.Ok && peersaved.status == std.fs.Ok && peer.info.file != old.info.file
    assert peersaved.info.file == peer.info.file && std.fs.same peersaved.info.revision peer.info.revision
    let path = std.fs.open (ref s) "work/art/shaders/gradient.wgsl" std.fs.READ (std.fs.any ())
    assert path.status == std.fs.Ok && path.info.file == old.info.file
    let byid = std.fs.lookup (ref s) old.info.file
    assert byid.status == std.fs.Ok && std.fs.same byid.info.revision old.info.revision
    fsclient.reads (ref s) byid.file "first"
    let stage = std.fs.open (ref s) "no/room" std.fs.WRITE (std.fs.any ())
    assert stage.status == std.fs.Ok
    assert (std.fs.close (ref s) stage.file std.fs.SYNC (fsclient.id 9)).status == std.fs.Full
    assert (std.fs.open (ref s) "no" std.fs.READ (std.fs.any ())).status == std.fs.Missing
    assert (std.fs.recover (ref s) (fsclient.id 9)).status == std.fs.Missing
    print "fs: nested publication reopened by path and ID, exhausted range left no prefix\n"
  }
}
