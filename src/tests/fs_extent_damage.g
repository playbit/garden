-- The body has four extents and the second one's page 1 is damaged on the
-- disk. A pin and an open check the descriptor alone, so the damage shows
-- where the block is read: Damaged to a read, and the end of a cell that
-- reads it through a mapping.
fn touch grant std.fs.Session, done wchan bool = {
  var s = grant
  let mapped, _, bytes = std.fs.mappayload s
  assert mapped == std.fs.Ok && bytes.len == fs_extents.NEW
  try send done (bytes[fs_extents.NEW - 1] == fs_large.sample (fs_extents.NEW - 1) 29)
  try send done (bytes[fs_large.EXTENT + 4096] == 0)
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let body = fs.open s "body" fs.READ (fs.any ())
  assert body.status == fs.Ok && load int body.info.descriptor 8 == fs_extents.NEW
  var page = arr 256 byte
  let intact, first = fs.read s body.file 0 page
  assert intact == fs.Ok && first == 256
  let damaged, got = fs.read s body.file (fs_large.EXTENT + 4096) page
  assert damaged == fs.Damaged && got == 0
  assert (fs.close s body.file 0 (fs_client.noid ())).status == fs.Ok
  let pinned, reader = fs.pin root body.info.blob
  assert pinned == fs.Ok
  let reached, mapped = channel bool 2
  let _ = try spawn cell touch (try reader) reached
  assert try recv mapped
  if let _ = recv mapped then panic "a damaged block was read through a mapping"
  let old = fs.recover s (fs_client.id 1)
  assert old.status == fs.Ok
  let status, grant = fs.pin root old.info.blob
  assert status == fs.Ok
  var session = try grant
  let held, _, bytes = fs.mappayload session
  assert held == fs.Ok && bytes.len == fs_extents.OLD
  assert sys.fs.blobs.same (sha256 bytes) old.info.descriptor[32..64]
  print "fs: damaged extent rejected and historical pin intact\n"
}
