-- Exercise the incremental live maps, a pinned reverse query and their
-- reconstruction on a second boot of the same disposable Garden disk.
fn iterator s ref std.fs.Session, blob std.fs.Digest -> std.fs.Token = {
  let r = std.fs.refs s blob
  assert r.status == std.fs.Ok
  r.file
}

-- IDs are positive. Zero leaves a slot unused. Each physical entry must
-- match exactly once, regardless of the order of an inverse-index walk.
fn members s ref std.fs.Session, blob std.fs.Digest, a int, b int, c int, d int = {
  var ids = arr 4 int
  ids[0] = a
  ids[1] = b
  ids[2] = c
  ids[3] = d
  let query = iterator s blob
  loop {
    var r = std.fs.next s query
    if r.status == std.fs.End then break
    assert r.status == std.fs.Ok && r.info.file > 0
    var matched = false
    for i in 0..ids.len {
      if ids[i] == r.info.file then {
        ids[i] = 0
        matched = true
        break
      }
    }
    assert matched
    fs_namespace.release s r.file
  }
  for id in ids { assert id == 0 }
  fs_namespace.release s query
}

fn single s ref std.fs.Session, info std.fs.FileInfo, parent int, name str = {
  let query = iterator s info.blob
  var r = std.fs.next s query
  assert r.status == std.fs.Ok && fs_moves.samebody r.info info && std.fs.same r.info.revision info.revision
  assert r.parent == parent && sys.fs.blobs.same r.data[0..r.count] name
  fs_namespace.release s r.file
  fs_moves.end s query
}

fn original s ref std.fs.Session, iter std.fs.Token, source std.fs.FileInfo, left int, right int, gate int, tail int, link int = {
  var seen = u32 0
  for _ in 0..4 {
    use sys.fs.blobs std.fs
    var r = fs.next s iter
    assert r.status == fs.Ok
    let name = r.data[0..r.count]
    var bit = u32 0
    if r.info.file == source.file then {
      assert blobs.same name "body" && r.parent == left
      assert fs.same r.info.revision source.revision && blobs.same r.info.blob source.blob
      bit = 1
    } else {
      let immediate = try r.info.alias
      assert blobs.same immediate.filesystem source.filesystem
      if r.info.file == gate then {
        assert immediate.file == source.file && r.parent == right && blobs.same name "gate"
        bit = 2
      } else if r.info.file == tail then {
        assert immediate.file == gate && r.parent == left && blobs.same name "tail"
        bit = 4
      } else {
        assert immediate.file == source.file && r.info.file == link && r.parent == left && blobs.same name "link"
        bit = 8
      }
    }
    assert seen & bit == 0
    seen = seen | bit
    fs_namespace.release s r.file
  }
  assert seen == 15
  fs_moves.end s iter
}

fn exercise root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs sys.fs.blobs
  let left = fs_client.save s "left" "left" 1
  let right = fs_client.save s "right" "right" 2
  let body = fs_client.save s "left/body" "old" 3
  let own = fs_client.save s "right/gate" "own" 4
  let gate = fs_aliases.metadata s "right/gate" fs.EDIT_INFO (fs_aliases.target body) 5
  let tail = fs_aliases.metadata s "left/tail" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target gate) 6
  let direct = fs_aliases.metadata s "left/link" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target body) 7
  var l = fs_namespace.delegated root left.file
  var r = fs_namespace.delegated root right.file
  single (ref l) left 0 ""
  members s body.blob body.file direct.file gate.file tail.file
  members (ref l) body.blob body.file direct.file 0 0
  members (ref r) body.blob 0 0 0 0
  members s own.blob 0 0 0 0
  var collision = body.blob
  collision[31] = collision[31] ^ 1
  members s collision 0 0 0 0
  let malformed = fs.call s { op = fs.REFS, count = 31 }
  assert malformed.status == fs.Invalid
  let pinned = iterator s body.blob
  let stolen = fs.next l pinned
  assert stolen.status == fs.Stale
  let parent = fs.lookup s 1
  let source = fs_moves.reader s "left/body"
  assert (fs.move s source parent "left/renamed" 0 (fs_client.id 8)).status == fs.Ok
  members (ref l) body.blob body.file direct.file 0 0
  members (ref r) body.blob 0 0 0 0
  let changed = fs_client.save s "left/renamed" "new" 9
  assert !blobs.same body.blob changed.blob
  members s body.blob 0 0 0 0
  members s changed.blob body.file direct.file gate.file tail.file
  members (ref l) changed.blob body.file direct.file 0 0
  let cleared = fs_aliases.metadata s "right/gate" fs.EDIT_INFO fs.Alias { None } 10
  assert cleared.file == gate.file && blobs.same cleared.blob own.blob
  members s own.blob gate.file tail.file 0 0
  members (ref l) own.blob 0 0 0 0
  members (ref r) own.blob gate.file 0 0 0
  original s pinned body left.file right.file gate.file tail.file direct.file
  let moved = fs.move s source parent "right/gate" 0 (fs_client.id 11)
  assert moved.status == fs.Ok && moved.info.file == body.file
  fs_namespace.release s parent.file
  fs_namespace.release s source.file
  let child = fs_aliases.metadata s "trash/deep/alias" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target body) 12
  members s changed.blob body.file direct.file child.file 0
  let tree = fs_moves.reader s "trash"
  assert (fs.delete s tree.file (fs_client.id 13)).status == fs.Ok
  fs_namespace.release s tree.file
  print "fs: scoped backlink chains, detach and pinned names verified\n"
}

fn finalview root ref std.fs.Root, s ref std.fs.Session = {
  let left = fs_atomic.saved s 1
  let right = fs_atomic.saved s 2
  let old = fs_atomic.saved s 3
  let own = fs_atomic.saved s 4
  let direct = fs_atomic.saved s 7
  let changed = fs_atomic.saved s 9
  var l = fs_namespace.delegated root left.file
  var r = fs_namespace.delegated root right.file
  members s changed.blob old.file direct.file 0 0
  members (ref l) changed.blob 0 0 0 0
  single (ref r) (fs_atomic.saved s 11) right.file "gate"
  members s old.blob 0 0 0 0
  members s own.blob 0 0 0 0
  let gate = fs_moves.reader s "right/gate"
  assert gate.info.file == old.file
  fs_namespace.release s gate.file
}

fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var root = fs.Root { endpointroot }
  var s = fs_client.connected (ref root)
  let phase = fs.recover s (fs_client.id 13)
  if phase.status == fs.Missing then {
    exercise (ref root) (ref s)
    finalview (ref root) (ref s)
  } else {
    assert phase.status == fs.Ok
    finalview (ref root) (ref s)
    print "fs: incremental backlink maps rebuilt and verified after reboot\n"
  }
}
