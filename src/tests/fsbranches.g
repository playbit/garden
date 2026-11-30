fn move s ref std.fs.Session, path str, to str, request u64 = {
  let source = fsmoves.reader s path
  let root = std.fs.lookup s 1
  assert (std.fs.move s source root to 0 (fsclient.id request)).status == std.fs.Ok
  fsnamespace.release s source.file
  fsnamespace.release s root.file
}

fn remove s ref std.fs.Session, path str, request u64 = {
  let source = fsmoves.reader s path
  assert (std.fs.delete s source.file (fsclient.id request)).status == std.fs.Ok
  fsnamespace.release s source.file
}

fn left s ref std.fs.Session = {
  let drafts = fsclient.save s "Drafts" "folder" 1
  let report = fsclient.save s "Drafts/report" "old" 2
  let notes = fsclient.save s "Drafts/notes" "notes" 3
  let out = fsclient.save s "Drafts/out" "out" 4
  let other = fsclient.save s "Other" "other" 5
  let inside = fsclient.save s "Other/notes" "inside" 6
  let a = fsclient.save s "A" "a" 7
  let b = fsclient.save s "B" "b" 8
  let body = fsclient.save s "body" "base body" 9
  let link = fsaliases.metadata s "link" (std.fs.WRITE + std.fs.EXCLUSIVE) (fsaliases.target body) 10
  move s "Drafts/out" "out" 11
  remove s "Drafts" 12
  remove s "Other" 13
  let changed = fsclient.save s "body" "left body" 14
  let twin = fsclient.save s "twins.txt" "left twin" 15
  move s "A" "B/A" 16
  print "fs: first offline branch published\n"
}

fn alternatives s ref std.fs.Session, token std.fs.Token = {
  use std.fs sys.fs.blobs
  let left = fsatomic.saved s 14
  let right = fsatomic.saved s 23
  let firststatus, a = fs.head s token 0
  let secondstatus, b = fs.head s token 1
  let end, unused = fs.head s token 2
  assert firststatus == fs.Ok && secondstatus == fs.Ok && end == fs.End
  let first = fs.same a.assignment left.revision
  assert fs.same b.assignment (if first then right.revision else left.revision)
  assert blobs.same a.descriptor (if first then left.descriptor else right.descriptor)
  assert blobs.same b.descriptor (if first then right.descriptor else left.descriptor)
}

fn merged s ref std.fs.Session = {
  use std.fs
  let drafts = fsmoves.reader s "Drafts"
  assert drafts.info.file == (fsatomic.saved s 1).file && !fs.hasblob drafts.info
  let folder = fsatomic.saved s 1
  fsrefs.members s folder.blob 0 0 0 0
  fsclient.body s "Drafts/report" "right report"
  fsmoves.missing s "Drafts/notes"
  fsclient.body s "Other" "right folder"
  fsmoves.missing s "Other/notes"
  fsclient.body s "out" "out"
  fsclient.body s "A/B" "b"
  fsclient.body s "A" "a"
  fsclient.body s "twins.txt" "left twin"
  let rival = fsatomic.saved s 24
  let r = fs.lookup s rival.file
  assert r.status == fs.Ok && fsmoves.samebody r.info rival
  fsclient.reads s r.file "right twin"
  var name = buffer byte
  for b in "twins [conflict: " { push name b }
  for b in sys.fs.resolver.names.digits rival.revision.epoch[0] 16 { push name b }
  for b in "].txt" { push name b }
  fsclient.body s name "right twin"
  let link = fsmoves.reader s "link"
  let body = fsmoves.reader s "body"
  alternatives s link.file
  let left = fsatomic.saved s 14
  let right = fsatomic.saved s 23
  assert !fs.same body.info.revision left.revision && !fs.same body.info.revision right.revision
  assert (fs.open s "body" fs.WRITE left.revision).status == fs.Conflict
  let alias = fsatomic.saved s 10
  fsrefs.members s body.info.blob body.info.file alias.file 0 0
  let removed = fs.delete s (fs.any ()) (fsclient.id 12)
  assert removed.status == fs.Ok && fs.same removed.info.revision (fsatomic.saved s 1).revision
  for id in 10000..10101 {
    let selected = fs.lookup s id
    if selected.status == fs.Missing then continue
    assert selected.status == fs.Ok
    let rev = selected.info.revision
    print "fs: merged row " id " " rev.epoch[0] " " rev.epoch[1] " " rev.serial "\n"
    fsnamespace.release s selected.file
  }
  let joined = fsclient.save s "body" "joined" 30
  alternatives s link.file
  let fresh = fsmoves.reader s "link"
  let end, unused = fs.head s fresh.file 1
  let ok, one = fs.head s fresh.file 0
  assert end == fs.End && ok == fs.Ok && sys.fs.blobs.same one.blob joined.blob
  print "fs: merged delete witnesses, fallback, names, backlinks and pinned heads verified\n"
}

fn main = {
  use std.fs
  let endpointroot, unused = endpoint fs.Attach
  var root = fs.Root { endpointroot }
  var s = fsclient.connected (ref root)
  if (fs.recover s (fsclient.id 1)).status == fs.Missing then {
    left (ref s)
  } else if (fs.recover s (fsclient.id 30)).status == fs.Missing then {
    merged (ref s)
  } else {
    fsclient.body (ref s) "link" "joined"
    let opened = fsmoves.reader (ref s) "link"
    let end, extra = fs.head s opened.file 1
    assert end == fs.End
    print "fs: superseded heads stayed superseded after remount\n"
  }
}
