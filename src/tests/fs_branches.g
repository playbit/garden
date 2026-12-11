fn move s ref std.fs.Session, path str, to str, request u64 = {
  let source = fs_moves.reader s path
  let root = std.fs.lookup s 1
  assert (std.fs.move s source root to 0 (fs_client.id request)).status == std.fs.Ok
  fs_namespace.release s source.file
  fs_namespace.release s root.file
}

fn remove s ref std.fs.Session, path str, request u64 = {
  let source = fs_moves.reader s path
  assert (std.fs.delete s source.file (fs_client.id request)).status == std.fs.Ok
  fs_namespace.release s source.file
}

fn left s ref std.fs.Session = {
  fs_client.save s "Drafts" "folder" 1
  fs_client.save s "Drafts/report" "old" 2
  fs_client.save s "Drafts/notes" "notes" 3
  fs_client.save s "Drafts/out" "out" 4
  fs_client.save s "Other" "other" 5
  fs_client.save s "Other/notes" "inside" 6
  fs_client.save s "A" "a" 7
  fs_client.save s "B" "b" 8
  let body = fs_client.save s "body" "base body" 9
  fs_aliases.metadata s "link" (std.fs.WRITE + std.fs.EXCLUSIVE) (fs_aliases.target body) 10
  move s "Drafts/out" "out" 11
  remove s "Drafts" 12
  remove s "Other" 13
  fs_client.save s "body" "left body" 14
  fs_client.save s "twins.txt" "left twin" 15
  move s "A" "B/A" 16
  print "fs: first offline branch published\n"
}

fn alternatives s ref std.fs.Session, token std.fs.Token = {
  use std.fs sys.fs.blobs
  let left = fs_atomic.saved s 14
  let right = fs_atomic.saved s 23
  let firststatus, a = fs.head s token 0
  let secondstatus, b = fs.head s token 1
  let end, _ = fs.head s token 2
  assert firststatus == fs.Ok && secondstatus == fs.Ok && end == fs.End
  let first = fs.same a.assignment left.revision
  assert fs.same b.assignment (if first then right.revision else left.revision)
  assert blobs.same a.descriptor (if first then left.descriptor else right.descriptor)
  assert blobs.same b.descriptor (if first then right.descriptor else left.descriptor)
}

fn merged s ref std.fs.Session = {
  use std.fs
  let drafts = fs_moves.reader s "Drafts"
  assert drafts.info.file == (fs_atomic.saved s 1).file && !fs.hasblob drafts.info
  let folder = fs_atomic.saved s 1
  fs_refs.members s folder.blob 0 0 0 0
  fs_client.body s "Drafts/report" "right report"
  fs_moves.missing s "Drafts/notes"
  fs_client.body s "Other" "right folder"
  fs_moves.missing s "Other/notes"
  fs_client.body s "out" "out"
  fs_client.body s "A/B" "b"
  fs_client.body s "A" "a"
  fs_client.body s "twins.txt" "left twin"
  let rival = fs_atomic.saved s 24
  let r = fs.lookup s rival.file
  assert r.status == fs.Ok && fs_moves.samebody r.info rival
  fs_client.reads s r.file "right twin"
  var name = buffer byte
  for b in "twins [conflict: " { push name b }
  for b in sys.fs.resolver.names.digits rival.revision.epoch[0] 16 { push name b }
  for b in "].txt" { push name b }
  fs_client.body s name "right twin"
  let link = fs_moves.reader s "link"
  let body = fs_moves.reader s "body"
  alternatives s link.file
  let left = fs_atomic.saved s 14
  let right = fs_atomic.saved s 23
  assert !fs.same body.info.revision left.revision && !fs.same body.info.revision right.revision
  assert (fs.open s "body" fs.WRITE left.revision).status == fs.Conflict
  let alias = fs_atomic.saved s 10
  fs_refs.members s body.info.blob body.info.file alias.file 0 0
  let removed = fs.delete s (fs.any ()) (fs_client.id 12)
  assert removed.status == fs.Ok && fs.same removed.info.revision (fs_atomic.saved s 1).revision
  for id in 10000..10101 {
    let selected = fs.lookup s id
    if selected.status == fs.Missing then continue
    assert selected.status == fs.Ok
    let rev = selected.info.revision
    print "fs: merged row " id " " rev.epoch[0] " " rev.epoch[1] " " rev.serial "\n"
    fs_namespace.release s selected.file
  }
  let joined = fs_client.save s "body" "joined" 30
  alternatives s link.file
  let fresh = fs_moves.reader s "link"
  let end, _ = fs.head s fresh.file 1
  let ok, one = fs.head s fresh.file 0
  assert end == fs.End && ok == fs.Ok && sys.fs.blobs.same one.blob joined.blob
  print "fs: merged delete witnesses, fallback, names, backlinks and pinned heads verified\n"
}

fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var root = fs.Root { endpointroot }
  var s = fs_client.connected (ref root)
  if (fs.recover s (fs_client.id 1)).status == fs.Missing then {
    left (ref s)
  } else if (fs.recover s (fs_client.id 30)).status == fs.Missing then {
    merged (ref s)
  } else {
    fs_client.body (ref s) "link" "joined"
    let opened = fs_moves.reader (ref s) "link"
    let end, _ = fs.head s opened.file 1
    assert end == fs.End
    print "fs: superseded heads stayed superseded after remount\n"
  }
}
