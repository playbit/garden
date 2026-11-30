fn move s ref std.fs.Session, path str, to str, request u64 = {
  let source = fsmoves.reader s path
  let dest = std.fs.lookup s 100
  assert (std.fs.move s source dest to 0 (fsclient.id request)).status == std.fs.Ok
  fsnamespace.release s source.file
  fsnamespace.release s dest.file
}

fn author item std.fs.FileInfo = {
  print "fspeer: author " item.revision.epoch[0] " " item.revision.epoch[1] "\n"
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var t = fsnamespace.delegated (ref root) 100
  var other = fsnamespace.delegated (ref root) (-1)
  let outside = fsclient.save (ref other) "outside" "private" 1
  fsclient.save (ref other) "pack" "bundle" 2
  fsaliases.metadata (ref other) "pack/external" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target outside) 3
  for i in 0..6 {
    var path = buffer byte
    for c in "pack/" { push path c }
    push path "abcdef"[i]
    fsclient.save (ref other) path "copy member" (u64 (10 + i))
  }
  let src = fsmoves.reader (ref other) "pack"
  let dest = fs.lookup t 100
  let copied = fs.copybetween (ref other) src (ref t) dest "bundle" 0 (fsclient.id 11)
  assert copied.status == fs.Ok && copied.info.file == 1000
  author copied.info
  print "fspeer: external " outside.file " "
  blobs.hex outside.filesystem
  print "\n"
  fsbranches.remove (ref t) "Drafts" 12
  fsbranches.remove (ref t) "Other" 13
  let writer = fsclient.opened (ref t) "body" fs.WRITE (fs.any ())
  fsclient.put (ref t) writer 0 "left body"
  let closed = fsclient.closeok (ref t) writer fs.SYNC_SAVE 14
  let pin = fs.result (fs.call (ref t) fs.Request { op = fs.VERIFY_SAVE, request = fsclient.id 14 })
  assert pin.status == fs.Ok && pin.info.file == closed.file
  assert (fs.result (fs.call (ref t) fs.Request { op = fs.RELEASE_SAVE, request = fsclient.id 14 })).status == fs.Ok
  fsclient.save (ref t) "twins.txt" "left twin" 15
  move (ref t) "A" "B/A" 16
  fsaliases.metadata (ref t) "mix" fs.EDIT_INFO (fsaliases.kind "note") 17
  let target = fsatomic.saved (ref t) 7
  fsaliases.metadata (ref t) "branchlink" fs.EDIT_INFO (fsaliases.target target) 18
  print "fspeer: left committed\n"
}
