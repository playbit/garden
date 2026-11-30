fn exercise service ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let scope = fsclient.save s "scope" "scope" 1
  let old = fsclient.save s "scope/out" "old" 2
  let src = fsclient.save s "scope/src" "folder" 3
  let child = fsclient.save s "scope/src/item" "bytes" 4
  let cut = scope.file % 10
  var session = fsnamespace.delegated service scope.file
  let parent = fs.lookup session scope.file
  let source = fsmoves.reader (ref session) "src"
  let p = fscopycross.pending (ref session) parent "out" 0 5
  var snapshot = fscopycross.exportfile (ref session) source p 0
  fsatomic.boundary cut 0
  if let tx = session.tx then {
    try send tx fs.Request { op = fs.COPY_IMPORT, file = p.file, count = snapshot.count, memory = snapshot.memory, request = fsclient.id 5 }
  } else panic "lost source session"
  drop session
  loop {
    let f = fsmoves.reader s "scope/out"
    fsnamespace.release s f.file
    if f.info.file != old.file then break
  }
  fsatomic.boundary cut 1
  var next = fsnamespace.delegated service scope.file
  let copied = fsmoves.reader (ref next) "out"
  assert (fs.delete next copied.file (fsclient.id 6)).status == fs.Ok
  let reused = fsclient.save (ref next) "out" "reused" 7
  assert reused.file != copied.info.file && reused.file != old.file
  fsatomic.boundary cut 2
}

fn main = {
  use std.fs
  let endpointroot, unused = endpoint fs.Attach
  var service = fs.Root { endpointroot }
  var s = fsclient.connected (ref service)
  let first = fs.recover s (fsclient.id 1)
  if first.status == fs.Missing then {
    exercise (ref service) (ref s)
    return
  }
  assert first.status == fs.Ok
  let cut = first.info.file % 10
  let old = fsatomic.saved (ref s) 2
  let src = fsatomic.saved (ref s) 3
  let child = fsatomic.saved (ref s) 4
  var narrow = fsnamespace.delegated (ref service) first.info.file
  let dir = fs.lookup narrow first.info.file
  let source = fsmoves.reader (ref narrow) "src"
  let copyreceipt = fs.recover narrow (fsclient.id 5)
  let it = fsmoves.listing (ref narrow) dir.file
  if cut == 0 then {
    assert copyreceipt.status == fs.Missing
    fsatomic.leaf (ref narrow) it "out" old "old"
    fsrefs.members (ref narrow) child.blob child.file 0 0 0
  } else {
    assert copyreceipt.status == fs.Ok && copyreceipt.info.file != src.file
    let replay = fs.copyat narrow source dir "unused" fs.EXCLUSIVE (fsclient.id 5)
    assert replay.status == fs.Ok && fsmoves.samebody replay.info copyreceipt.info && fs.same replay.info.revision copyreceipt.info.revision
    fsmoves.missing (ref narrow) "unused"
    if cut == 1 then {
      let folder = fsnamespace.entry (ref narrow) it "out"
      assert fsmoves.samebody folder.info copyreceipt.info
      let entries = fsmoves.listing (ref narrow) folder.file
      var fresh = child
      fresh.file = folder.info.file + 1
      let lookup = fs.lookup narrow fresh.file
      assert lookup.status == fs.Ok && !fs.same lookup.info.revision folder.info.revision
      fresh.revision = lookup.info.revision
      fsnamespace.release (ref narrow) lookup.file
      fsatomic.leaf (ref narrow) entries "item" fresh "bytes"
      fsmoves.end (ref narrow) entries
      fsrefs.members (ref narrow) child.blob child.file fresh.file 0 0
      fsnamespace.release (ref narrow) folder.file
    } else {
      let reused = fsatomic.saved (ref narrow) 7
      fsatomic.leaf (ref narrow) it "out" reused "reused"
      assert (fs.lookup narrow copyreceipt.info.file).status == fs.Missing
      fsrefs.members (ref narrow) child.blob child.file 0 0 0
    }
  }
  fsmoves.listed (ref narrow) it "src" src
  fsmoves.end (ref narrow) it
  fsmoves.check (ref narrow) "src/item" child "bytes"
  assert (fs.recover s (fsclient.id 5)).status == fs.Missing
  print "fs: copy tree, indexes and receipt after power cut " cut "\n"
}
