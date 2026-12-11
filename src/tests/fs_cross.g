-- A second sys.fs cell gives its own root a different mount ID. Its tokens
-- and File IDs can numerically coincide with those on the first mount.
fn another rx rchan std.fs.Attach, filesystem arr 16 byte = {
  var mount = sys.fs.Mount { root = rx, filesystem = filesystem, first = 2, last = 100 }
  mount.epoch[0] = 1
  sys.fs.run mount std.fs.Ok
}

fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var service = fs.Root { endpointroot }
  var s = fs_client.connected (ref service)
  let root = fs.lookup s 1
  let source = fs_moves.reader (ref s) "b"
  var foreignid = root.info.filesystem
  foreignid[0] = foreignid[0] ^ 1
  let tx, rx = channel fs.Attach 1
  let _ = try spawn cell another rx foreignid
  var otherroot = fs.Root { tx }
  var other = fs_client.connected (ref otherroot)
  let foreign = fs.lookup other 1
  assert foreign.status == fs.Ok
  let target = fs_client.save (ref other) "b" "foreign" 1
  assert (fs.move s source foreign "b" 0 (fs_client.id 15)).status == fs.CrossFilesystem
  let remote = fs_moves.reader (ref other) "b"
  assert (fs.move s remote root "b" 0 (fs_client.id 15)).status == fs.CrossFilesystem
  assert (fs.move s remote foreign "b" 0 (fs_client.id 15)).status == fs.CrossFilesystem
  fs_moves.check (ref s) "b" source.info "source"
  fs_moves.check (ref other) "b" target "foreign"
  assert (fs.recover s (fs_client.id 15)).status == fs.Missing
  print "fs: cross-filesystem refusal preserved both bindings\n"
}
