-- Append one raw v4 edit to fs_edit_mount's one-generation archive.
-- Case 0 moves scope/item to b. Cases 1–5 respectively delete the grant
-- root, move under self, reuse a receipt, misnumber the generation, and
-- move beyond the granted parent. Each copy has the same valid prefix.
fn main = {
  let _, boot = endpoint sys.fs.Mount
  var m = try recv boot
  if let archive = m.archive then {
    assert recordmount archive == 0
  } else panic "fixture needs the archive"
  let variant = m.first - 7100
  assert variant >= 0 && variant <= 5
  var wire = arr 97 byte
  store wire 0 (load u64 "GRDNFIL4" 0)
  store wire 8 (fs_client.id 2)
  store wire 24 m.filesystem
  store wire 40 (int 7001)
  store wire 48 m.epoch
  store wire 64 (u64 2)
  store wire 72 (int 1)
  store wire 80 (int 1)
  wire[96] = 98
  var n = wire.len
  if variant == 1 then {
    store wire 72 (int 7001)
    store wire 80 (int 0)
    n = 96
  }
  if variant == 2 then store wire 80 (int 7001)
  if variant == 3 then store wire 8 (fs_client.id 1)
  if variant == 4 then store wire 64 (u64 3)
  if variant == 5 then store wire 72 (int 7000)
  assert recordstage n == 0
  assert recordwrite 0 wire[0..n] == 0
  assert recordfinish (sys.fs.key 2) > 0
  sys.fs.run m std.fs.Ok
}
