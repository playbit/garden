-- A second sys.fs cell gives its own root a different mount ID. Its tokens
-- and File IDs can numerically coincide with those on the first mount.
fn another rx rchan std.fs.Attach, filesystem arr 16 byte = {
  var mount = sys.fs.Mount { root = rx, filesystem = filesystem, first = 2, last = 100 }
  mount.epoch[0] = 1
  sys.fs.run mount std.fs.Ok
}

fn main = {
  let endpointroot, unused = endpoint std.fs.Attach
  var service = std.fs.Root { endpointroot }
  var s = fsclient.connected (ref service)
  let root = std.fs.lookup s 1
  let source = fsmoves.reader (ref s) "b"
  var foreignid = root.info.filesystem
  foreignid[0] = foreignid[0] ^ 1
  let tx, rx = channel std.fs.Attach 1
  let guest = try spawn another rx foreignid
  var otherroot = std.fs.Root { tx }
  var other = fsclient.connected (ref otherroot)
  let foreign = std.fs.lookup other 1
  assert foreign.status == std.fs.Ok
  let target = fsclient.save (ref other) "b" "foreign" 1
  assert (std.fs.move s source foreign "b" 0 (fsclient.id 15)).status == std.fs.CrossFilesystem
  let remote = fsmoves.reader (ref other) "b"
  assert (std.fs.move s remote root "b" 0 (fsclient.id 15)).status == std.fs.CrossFilesystem
  assert (std.fs.move s remote foreign "b" 0 (fsclient.id 15)).status == std.fs.CrossFilesystem
  fsmoves.check (ref s) "b" source.info "source"
  fsmoves.check (ref other) "b" target "foreign"
  assert (std.fs.recover s (fsclient.id 15)).status == std.fs.Missing
  print "fs: cross-filesystem refusal preserved both bindings\n"
}
