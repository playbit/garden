fn move s ref std.fs.Session, path str, to str, request u64 = {
  let source = fs_moves.reader s path
  let dest = std.fs.lookup s 100
  assert (std.fs.move s source dest to 0 (fs_client.id request)).status == std.fs.Ok
  fs_namespace.release s source.file
  fs_namespace.release s dest.file
}

fn author item std.fs.FileInfo = {
  print "fspeer: author " item.revision.epoch[0] " " item.revision.epoch[1] "\n"
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var t = fs_namespace.delegated (ref root) 100
  var other = fs_namespace.delegated (ref root) (-1)
  let outside = fs_client.save (ref other) "outside" "private" 1
  fs_client.save (ref other) "pack" "bundle" 2
  fs_aliases.metadata (ref other) "pack/external" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target outside) 3
  for i in 0..6 {
    var path = buffer byte
    for c in "pack/" { push path c }
    push path "abcdef"[i]
    fs_client.save (ref other) path "copy member" (u64 (10 + i))
  }
  let src = fs_moves.reader (ref other) "pack"
  let dest = fs.lookup t 100
  let copied = fs.copybetween (ref other) src (ref t) dest "bundle" 0 (fs_client.id 11)
  assert copied.status == fs.Ok && copied.info.file == 1000
  author copied.info
  print "fspeer: external " outside.file " "
  blobs.hex outside.filesystem
  print "\n"
  fs_branches.remove (ref t) "Drafts" 12
  fs_branches.remove (ref t) "Other" 13
  let writer = fs_client.opened (ref t) "body" fs.WRITE (fs.any ())
  fs_client.put (ref t) writer 0 "left body"
  fs_client.closeok (ref t) writer fs.SYNC 14
  fs_client.save (ref t) "twins.txt" "left twin" 15
  move (ref t) "A" "B/A" 16
  fs_aliases.metadata (ref t) "mix" fs.EDIT_INFO (fs_aliases.kind "note") 17
  let target = fs_atomic.saved (ref t) 7
  fs_aliases.metadata (ref t) "branchlink" fs.EDIT_INFO (fs_aliases.target target) 18
  print "fspeer: left committed\n"
}
