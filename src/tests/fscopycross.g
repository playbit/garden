fn pending s ref std.fs.Session, dest std.fs.Result, name str, mode int, n u64 -> std.fs.Result = {
  use std.fs
  let r = fs.result (fs.call s fs.Request { op = fs.COPY_PREPARE, destination = dest.file, filesystem = dest.info.filesystem, path = name, mode = mode, request = fsclient.id n })
  assert r.status == fs.Ok && r.info.file == 0
  r
}

fn exportfile s ref std.fs.Session, file std.fs.Result, prepare std.fs.Result, mode int -> std.fs.Reply = {
  use std.fs
  let r = fs.call s fs.Request { op = fs.COPY_EXPORT, file = file.file, mode = mode, expected = prepare.file, filesystem = file.info.filesystem }
  assert r.status == fs.Ok
  r
}

fn races left ref std.fs.Session, source std.fs.Result, right ref std.fs.Session, dest std.fs.Result = {
  use std.fs
  let pre = pending right dest "race" fs.EXCLUSIVE 11
  var packet = exportfile left source pre fs.EXCLUSIVE
  let won = fsclient.save right "race" "winner" 12
  let fail = fs.call right fs.Request { op = fs.COPY_IMPORT, file = pre.file, memory = packet.memory, count = packet.count, request = fsclient.id 11 }
  assert fail.status == fs.Occupied && (fs.recover right (fsclient.id 11)).status == fs.Missing
  fsclient.body right "race" "winner"
  let one = pending right dest "one" 0 13
  let two = pending right dest "two" 0 14
  var signed = exportfile left source one 0
  let wrong = fs.call right fs.Request { op = fs.COPY_IMPORT, file = two.file, memory = signed.memory, count = signed.count, request = fsclient.id 14 }
  assert wrong.status == fs.Denied
  let memory = try memcreate 4096
  let empty = fs.call right fs.Request { op = fs.COPY_IMPORT, file = one.file, memory = Some memory, count = 96, request = fsclient.id 13 }
  assert empty.status == fs.Denied
  let large = pending right dest "size" 0 15
  let oversized = try memcreate (sys.fs.copytransfer.LIMIT + 4096)
  assert memsize oversized == sys.fs.copytransfer.LIMIT + 4096
  let refused = fs.call right fs.Request { op = fs.COPY_IMPORT, file = large.file, memory = Some oversized, count = 96, request = fsclient.id 15 }
  assert refused.status == fs.Invalid && (fs.recover right (fsclient.id 15)).status == fs.Missing
  fsmoves.missing right "size"
  fsmoves.missing right "one"
  fsmoves.missing right "two"
}

fn reparented left ref std.fs.Session, source std.fs.Result, right ref std.fs.Session, root std.fs.Result = {
  let dir = fsclient.save right "base" "" 20
  for i in 0..2 {
    use std.fs
    let holder = fsmoves.reader right "base"
    let request = u64 (21 + i * 3)
    let staged = pending right holder "child" 0 request
    var snapshot = exportfile left source staged 0
    let set = fsaliases.metadata right "base" fs.EDIT_INFO (fsaliases.target root.info) (request + 1)
    if i == 1 then {
      let cleared = fsaliases.metadata right "base" fs.EDIT_INFO fs.Alias { None } (request + 2)
    }
    let failed = fs.call right fs.Request { op = fs.COPY_IMPORT, file = staged.file, request = fsclient.id request, count = snapshot.count, memory = snapshot.memory }
    assert failed.status == fs.Conflict && (fs.recover right (fsclient.id request)).status == fs.Missing
    fsmoves.missing right "base/child"
    if i == 0 then {
      let cleared = fsaliases.metadata right "base" fs.EDIT_INFO fs.Alias { None } (request + 2)
    }
    fsnamespace.release right holder.file
  }
}

fn main = {
  use std.fs sys.fs.blobs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var left = fsclient.connected (ref service)
  var right = fsnamespace.delegated (ref service) (-1)
  let dest = fs.lookup right 1
  let local = fs.lookup left 1
  assert dest.status == fs.Ok && local.status == fs.Ok && !blobs.same local.info.filesystem dest.info.filesystem
  let z = fsclient.save (ref left) "album/z" "local bytes" 1
  let other = fsclient.save (ref right) "dir/decoy" "unrelated" 1
  assert z.file == other.file
  let zref = fsmoves.reader (ref left) "album/z"
  let twin = fscopy.cp (ref left) zref local "album/twin" fs.COPY_SHALLOW 2
  fsnamespace.release (ref left) zref.file
  let link = fsaliases.metadata (ref left) "album/b" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target z) 3
  let chain = fsaliases.metadata (ref left) "album/a" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target link) 4
  let pointer = fsaliases.metadata (ref right) "pointer" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target other) 2
  let handle = fsaliases.inspect (ref right) dest.file "pointer"
  let imported = fs.copybetween (ref right) handle (ref left) local "album/external" fs.COPY_SHALLOW (fsclient.id 5)
  assert imported.status == fs.Ok
  let original = try imported.info.alias
  assert original.file == z.file && blobs.same original.filesystem dest.info.filesystem
  assert (fs.open left "album/external" fs.READ (fs.any ())).status == fs.Denied
  let source = fsmoves.reader (ref left) "album"
  let copied = fs.copybetween (ref left) source (ref right) dest "transport" 0 (fsclient.id 6)
  assert copied.status == fs.Ok && blobs.same copied.info.filesystem dest.info.filesystem
  let root = fsmoves.reader (ref right) "transport"
  let target = fsmoves.reader (ref right) "transport/z"
  fscopy.link (ref right) root.file "b" target.info
  let alias = fsaliases.inspect (ref right) root.file "b"
  fscopy.link (ref right) root.file "a" alias.info
  fscopy.link (ref right) root.file "external" other
  fsclient.body (ref right) "transport/a" "local bytes"
  fsclient.body (ref right) "transport/external" "unrelated"
  let external = fsaliases.inspect (ref right) root.file "external"
  fsrefs.members (ref right) other.blob other.file pointer.file external.info.file 0
  let dupe = fsmoves.reader (ref right) "transport/twin"
  assert blobs.same dupe.info.descriptor z.descriptor && blobs.same dupe.info.blob target.info.blob
  fsnamespace.release (ref right) dupe.file
  fsnamespace.release (ref right) external.file
  fsnamespace.release (ref right) alias.file
  fsnamespace.release (ref right) target.file
  fsnamespace.release (ref right) root.file
  fsnamespace.release (ref right) handle.file
  races (ref left) source (ref right) dest
  reparented (ref left) source (ref right) dest
  let replay = fs.copybetween (ref left) source (ref right) dest "unused" 0 (fsclient.id 6)
  assert replay.status == fs.Ok && replay.info.file == copied.info.file
  fsmoves.missing (ref right) "unused"
  print "fs: independent mounts preserved immediate references, shared bytes and destination authority\n"
}
