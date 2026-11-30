-- The prefix is one root-granted v7 publication of scope/item (7001).
-- Install a raw v5 suffix, then use the real mount and private session code.
fn mounted input sys.fs.Mount = {
  var m = input
  sys.fs.run m std.fs.Ok
}

-- A type-only edit must inherit the complete old descriptor and ID.
-- The parent really is bodyless, but the child grant cannot edit it.
-- The alias entry is in scope; its proposed immediate target is outside.
fn main = {
  use sys.fs
  let admin, boot = endpoint fs.Mount
  var m = try recv boot
  if let archive = m.archive then {
    assert recordmount archive == 0
  } else panic "fixture needs the archive"
  let variant = m.first - 7200
  assert variant >= 0 && variant <= 4
  var first = arr 168 byte
  var prefix = arr 433 byte
  let extent = recordread (fs.key 1) 0 prefix
  assert extent == 144 + 140 + 5 + 140 + 4
  store first 24 m.filesystem
  store first 40 (int 7001)
  for i in 0..96 { first[72 + i] = prefix[144 + 145 + 40 + i] }
  var wire = arr 236 byte
  for i in 0..first.len { wire[i] = first[i] }
  store wire 0 (load u64 "GRDNFIL5" 0)
  store wire 8 (fsclient.id 2)
  store wire 48 m.epoch
  store wire 64 (u64 2)
  store wire 184 (int 1)
  store wire 192 (u64 2)
  store wire 224 (int 4)
  for i in 0..4 { wire[232 + i] = "note"[i] }
  var n = wire.len
  if variant == 1 || variant == 2 then { for i in 72..168 { wire[i] = 0 } }
  if variant == 2 then {
    store wire 40 (int 7000)
    store wire 184 (int 7001)
  }
  if variant == 3 then {
    store wire 184 (int 7001)
    store wire 192 (u64 4)
    store wire 200 m.filesystem
    store wire 216 (int 7000)
    store wire 224 (int 0)
    n = 232
  }
  if variant == 4 then {
    store wire 192 (u64 1)
    store wire 224 (int 0)
    n = 232
    store wire 112 (fs.blobs.CAPACITY - fs.blobs.HEADER + 1)
    store wire 72 (sha256 wire[104..168])
  }
  assert recordstage n == 0
  assert recordwrite 0 wire[0..n] == 0
  assert recordfinish (fs.key 2) > 0
  let external = clone m.root
  let sendroot, requests = channel std.fs.Attach 1
  m.root = requests
  let worker = go mounted m
  var root = std.fs.Root { sendroot }
  let admission, session = std.fs.session (ref root)
  if variant == 0 then {
    assert admission == std.fs.Ok && fs.history.len == 2
    if let opened = session then drop opened
  } else {
    assert admission == std.fs.Damaged && fs.history.len == 1
    assert fs.tree.nodes.len == 3 && fs.tree.bindings.len == 3
    let item = fs.tree.infoat (fs.tree.byid 7001) 1
    let parent = fs.tree.infoat (fs.tree.byid 7000) 1
    assert item.kind.len == 0 && parent.kind.len == 0
    if let leaked = item.alias then panic "partial alias"
    assert fs.blobs.same item.blob first[72..104] && fs.blobs.same item.descriptor first[104..168]
    assert fs.receipt 1 (fsclient.id 2) == 0 && fs.receipt 7001 (fsclient.id 2) == 0
    print "fs: rejected v5 record left the original generation intact\n"
  }
  for a in external { try send root.tx a }
}
