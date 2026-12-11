fn exercise service ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let scope = fs_client.save s "scope" "scope" 1
  let old = fs_client.save s "scope/out" "old" 2
  fs_client.save s "scope/src" "folder" 3
  fs_client.save s "scope/src/item" "bytes" 4
  let cut = scope.file % 10
  var session = fs_namespace.delegated service scope.file
  let parent = fs.lookup session scope.file
  let source = fs_moves.reader (ref session) "src"
  let p = fs_copy_cross.pending (ref session) parent "out" 0 5
  var snapshot = fs_copy_cross.exportfile (ref session) source p 0
  fs_atomic.boundary cut 0
  if let tx = session.tx then {
    try send tx fs.Request { op = fs.COPY_IMPORT, file = p.file, count = snapshot.count, memory = snapshot.memory, request = fs_client.id 5 }
  } else panic "lost source session"
  drop session
  loop {
    let f = fs_moves.reader s "scope/out"
    fs_namespace.release s f.file
    if f.info.file != old.file then break
  }
  fs_atomic.boundary cut 1
  var next = fs_namespace.delegated service scope.file
  let copied = fs_moves.reader (ref next) "out"
  assert (fs.delete next copied.file (fs_client.id 6)).status == fs.Ok
  let reused = fs_client.save (ref next) "out" "reused" 7
  assert reused.file != copied.info.file && reused.file != old.file
  fs_atomic.boundary cut 2
}

fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var service = fs.Root { endpointroot }
  var s = fs_client.connected (ref service)
  let first = fs.recover s (fs_client.id 1)
  if first.status == fs.Missing then {
    exercise (ref service) (ref s)
    return
  }
  assert first.status == fs.Ok
  let cut = first.info.file % 10
  let old = fs_atomic.saved (ref s) 2
  let src = fs_atomic.saved (ref s) 3
  let child = fs_atomic.saved (ref s) 4
  var narrow = fs_namespace.delegated (ref service) first.info.file
  let dir = fs.lookup narrow first.info.file
  let source = fs_moves.reader (ref narrow) "src"
  let copyreceipt = fs.recover narrow (fs_client.id 5)
  let it = fs_moves.listing (ref narrow) dir.file
  if cut == 0 then {
    assert copyreceipt.status == fs.Missing
    fs_atomic.leaf (ref narrow) it "out" old "old"
    fs_refs.members (ref narrow) child.blob child.file 0 0 0
  } else {
    assert copyreceipt.status == fs.Ok && copyreceipt.info.file != src.file
    let replay = fs.copyat narrow source dir "unused" fs.EXCLUSIVE (fs_client.id 5)
    assert replay.status == fs.Ok && fs_moves.samebody replay.info copyreceipt.info && fs.same replay.info.revision copyreceipt.info.revision
    fs_moves.missing (ref narrow) "unused"
    if cut == 1 then {
      let folder = fs_namespace.entry (ref narrow) it "out"
      assert fs_moves.samebody folder.info copyreceipt.info
      let entries = fs_moves.listing (ref narrow) folder.file
      var fresh = child
      fresh.file = folder.info.file + 1
      let lookup = fs.lookup narrow fresh.file
      assert lookup.status == fs.Ok && !fs.same lookup.info.revision folder.info.revision
      fresh.revision = lookup.info.revision
      fs_namespace.release (ref narrow) lookup.file
      fs_atomic.leaf (ref narrow) entries "item" fresh "bytes"
      fs_moves.end (ref narrow) entries
      fs_refs.members (ref narrow) child.blob child.file fresh.file 0 0
      fs_namespace.release (ref narrow) folder.file
    } else {
      let reused = fs_atomic.saved (ref narrow) 7
      fs_atomic.leaf (ref narrow) it "out" reused "reused"
      assert (fs.lookup narrow copyreceipt.info.file).status == fs.Missing
      fs_refs.members (ref narrow) child.blob child.file 0 0 0
    }
  }
  fs_moves.listed (ref narrow) it "src" src
  fs_moves.end (ref narrow) it
  fs_moves.check (ref narrow) "src/item" child "bytes"
  assert (fs.recover s (fs_client.id 5)).status == fs.Missing
  print "fs: copy tree, indexes and receipt after power cut " cut "\n"
}
