fn pending s ref std.fs.Session, dest std.fs.Result, name str, mode int, n u64 -> std.fs.Result = {
  use std.fs
  let r = fs.result (fs.call s { op = fs.COPY_PREPARE, destination = dest.file, filesystem = dest.info.filesystem, path = name, mode = mode, request = fs_client.id n })
  assert r.status == fs.Ok && r.info.file == 0
  r
}

fn exportfile s ref std.fs.Session, file std.fs.Result, prepare std.fs.Result, mode int -> std.fs.Reply = {
  let r = std.fs.call s { op = std.fs.COPY_EXPORT, file = file.file, mode = mode, expected = prepare.file, filesystem = file.info.filesystem }
  assert r.status == std.fs.Ok
  r
}

fn races left ref std.fs.Session, source std.fs.Result, right ref std.fs.Session, dest std.fs.Result = {
  use std.fs
  let pre = pending right dest "race" fs.EXCLUSIVE 11
  var packet = exportfile left source pre fs.EXCLUSIVE
  fs_client.save right "race" "winner" 12
  let fail = fs.call right { op = fs.COPY_IMPORT, file = pre.file, memory = packet.memory, count = packet.count, request = fs_client.id 11 }
  assert fail.status == fs.Occupied && (fs.recover right (fs_client.id 11)).status == fs.Missing
  fs_client.body right "race" "winner"
  let one = pending right dest "one" 0 13
  let two = pending right dest "two" 0 14
  var signed = exportfile left source one 0
  let wrong = fs.call right { op = fs.COPY_IMPORT, file = two.file, memory = signed.memory, count = signed.count, request = fs_client.id 14 }
  assert wrong.status == fs.Denied
  let memory = try memcreate 4096
  let empty = fs.call right { op = fs.COPY_IMPORT, file = one.file, memory = Some memory, count = 96, request = fs_client.id 13 }
  assert empty.status == fs.Denied
  let large = pending right dest "size" 0 15
  let oversized = try memcreate (sys.fs.copy_transfer.LIMIT + 4096)
  assert memsize oversized == sys.fs.copy_transfer.LIMIT + 4096
  let refused = fs.call right { op = fs.COPY_IMPORT, file = large.file, memory = Some oversized, count = 96, request = fs_client.id 15 }
  assert refused.status == fs.Invalid && (fs.recover right (fs_client.id 15)).status == fs.Missing
  fs_moves.missing right "size"
  fs_moves.missing right "one"
  fs_moves.missing right "two"
}

fn reparented left ref std.fs.Session, source std.fs.Result, right ref std.fs.Session, root std.fs.Result = {
  fs_client.save right "base" "" 20
  for i in 0..2 {
    use std.fs
    let holder = fs_moves.reader right "base"
    let request = u64 (21 + i * 3)
    let staged = pending right holder "child" 0 request
    var snapshot = exportfile left source staged 0
    fs_aliases.metadata right "base" fs.EDIT_INFO (fs_aliases.target root.info) (request + 1)
    if i == 1 then { fs_aliases.metadata right "base" fs.EDIT_INFO fs.Alias { None } (request + 2) }
    let failed = fs.call right { op = fs.COPY_IMPORT, file = staged.file, request = fs_client.id request, count = snapshot.count, memory = snapshot.memory }
    assert failed.status == fs.Conflict && (fs.recover right (fs_client.id request)).status == fs.Missing
    fs_moves.missing right "base/child"
    if i == 0 then { fs_aliases.metadata right "base" fs.EDIT_INFO fs.Alias { None } (request + 2) }
    fs_namespace.release right holder.file
  }
}

fn main = {
  use std.fs sys.fs.blobs
  let tx, _ = endpoint fs.Attach
  var service = fs.Root { tx }
  var left = fs_client.connected (ref service)
  var right = fs_namespace.delegated (ref service) (-1)
  let dest = fs.lookup right 1
  let local = fs.lookup left 1
  assert dest.status == fs.Ok && local.status == fs.Ok && !blobs.same local.info.filesystem dest.info.filesystem
  let z = fs_client.save (ref left) "album/z" "local bytes" 1
  let other = fs_client.save (ref right) "dir/decoy" "unrelated" 1
  assert z.file == other.file
  let zref = fs_moves.reader (ref left) "album/z"
  fs_copy.cp (ref left) zref local "album/twin" fs.COPY_SHALLOW 2
  fs_namespace.release (ref left) zref.file
  let link = fs_aliases.metadata (ref left) "album/b" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target z) 3
  fs_aliases.metadata (ref left) "album/a" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target link) 4
  let pointer = fs_aliases.metadata (ref right) "pointer" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target other) 2
  let handle = fs_aliases.inspect (ref right) dest.file "pointer"
  let imported = fs.copybetween (ref right) handle (ref left) local "album/external" fs.COPY_SHALLOW (fs_client.id 5)
  assert imported.status == fs.Ok
  let original = try imported.info.alias
  assert original.file == z.file && blobs.same original.filesystem dest.info.filesystem
  assert (fs.open left "album/external" fs.READ (fs.any ())).status == fs.Denied
  let source = fs_moves.reader (ref left) "album"
  let copied = fs.copybetween (ref left) source (ref right) dest "transport" 0 (fs_client.id 6)
  assert copied.status == fs.Ok && blobs.same copied.info.filesystem dest.info.filesystem
  let root = fs_moves.reader (ref right) "transport"
  let target = fs_moves.reader (ref right) "transport/z"
  fs_copy.link (ref right) root.file "b" target.info
  let alias = fs_aliases.inspect (ref right) root.file "b"
  fs_copy.link (ref right) root.file "a" alias.info
  fs_copy.link (ref right) root.file "external" other
  fs_client.body (ref right) "transport/a" "local bytes"
  fs_client.body (ref right) "transport/external" "unrelated"
  let external = fs_aliases.inspect (ref right) root.file "external"
  fs_refs.members (ref right) other.blob other.file pointer.file external.info.file 0
  let dupe = fs_moves.reader (ref right) "transport/twin"
  assert blobs.same dupe.info.descriptor z.descriptor && blobs.same dupe.info.blob target.info.blob
  fs_namespace.release (ref right) dupe.file
  fs_namespace.release (ref right) external.file
  fs_namespace.release (ref right) alias.file
  fs_namespace.release (ref right) target.file
  fs_namespace.release (ref right) root.file
  fs_namespace.release (ref right) handle.file
  races (ref left) source (ref right) dest
  reparented (ref left) source (ref right) dest
  let replay = fs.copybetween (ref left) source (ref right) dest "unused" 0 (fs_client.id 6)
  assert replay.status == fs.Ok && replay.info.file == copied.info.file
  fs_moves.missing (ref right) "unused"
  print "fs: independent mounts preserved immediate references, shared bytes and destination authority\n"
}
