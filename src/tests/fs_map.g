-- tests.fs_map: one sealed body the size of a CJK font face, mapped whole by
-- two cells that each read 256 KiB of it twice over. A disk's first boot
-- writes the file and ends. Each later boot pins, maps and reads it from
-- two cells, the first holding its mapping while the second reads, and
-- prints the time of each step (docs/measurements/blob-map.md).
const SIZE int = 36174296

-- Each page starts with its own byte offset. The rest counts modulo 251.
fn sample offset int -> byte = {
  let i = offset % 4096
  if i < 8 then return byte (u64 (offset - i) >> u64 (i * 8) & 255)
  byte (i % 251)
}

fn stream s ref std.fs.Session, file std.fs.Token = {
  use std.fs
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  for p in 0..fs.WINDOW { data[p] = byte (p % 4096 % 251) }
  var offset = 0
  while offset < SIZE {
    let n = if SIZE - offset < fs.WINDOW then SIZE - offset else fs.WINDOW
    for p in 0..(n + 4095) / 4096 { store data (p * 4096) (offset + p * 4096) }
    let status, count = fs.writememory s file offset (clone mem) n
    assert status == fs.Ok && count == n
    offset = offset + n
  }
}

fn check bytes str, first int, count int = {
  for i in 0..count { assert bytes[first + i] == sample (first + i) }
}

-- 64 KiB at the start, where a font's table directory is, and 192 KiB
-- 20 MiB in: two of the store's blocks.
fn near bytes str = {
  check bytes 0 65536
  check bytes 20971520 196608
}

-- 4 KiB at each of 64 places from the first byte to the last page: every
-- one of the store's blocks.
fn spread bytes str = { for k in 0..64 { check bytes (k * (SIZE - 4096) / 63) 4096 } }

fn since start MonoTime -> int = (monotime () - start) / 1us

fn reads who str, bytes str = {
  assert bytes.len == SIZE
  var t = monotime ()
  near bytes
  print "fs_map: " who " read 256 KiB in two places in " (since t) " us\n"
  t = monotime ()
  spread bytes
  print "fs_map: " who " read 256 KiB in 64 places in " (since t) " us\n"
  t = monotime ()
  spread bytes
  print "fs_map: " who " read the 64 places again in " (since t) " us\n"
}

-- The second reader's only filesystem authority is its pin.
fn second grant std.fs.Session, done wchan bool, held rchan bool = {
  var s = grant
  var t = monotime ()
  let mapped, info, bytes = std.fs.mappayload s
  assert mapped == std.fs.Ok && load int info.descriptor 8 == SIZE
  print "fs_map: second mapped in " (since t) " us\n"
  reads "second" bytes
  try send done true
  let _ = recv held
}

fn measure root ref std.fs.Root, blob std.fs.Digest = {
  use std.fs
  print "fs_map: started\n"
  var t = monotime ()
  let status, pinned = fs.pin root blob
  assert status == fs.Ok
  var s = try pinned
  print "fs_map: first pinned in " (since t) " us\n"
  t = monotime ()
  let mapped, info, bytes = fs.mappayload s
  assert mapped == fs.Ok && load int info.descriptor 8 == SIZE
  print "fs_map: first mapped in " (since t) " us\n"
  reads "first" bytes
  t = monotime ()
  let again, other = fs.pin root blob
  assert again == fs.Ok
  print "fs_map: second pinned in " (since t) " us\n"
  let notify, done = channel bool 1
  let release, held = channel bool 1
  let _ = try spawn cell second (try other) notify held
  assert try recv done
  print "fs_map: both cells hold the body\n"
  try send release true
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let saved = fs.recover s (fs_client.id 1)
  if saved.status == fs.Missing then {
    let file = fs_client.opened s "face" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    stream s file
    let _ = fs_client.closeok s file fs.SYNC 1
    print "fs_map: wrote " SIZE " bytes\n"
    return
  }
  assert saved.status == fs.Ok && load int saved.info.descriptor 8 == SIZE
  drop s
  measure (ref root) saved.info.blob
  print "fs_map: both cells read the same body\n"
}
