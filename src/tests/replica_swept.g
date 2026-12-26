-- Fill a project's disk with closed branches, so that the filesystem gives up
-- the contents of the older ones. Then save on Main again. Used by
-- tests/fs-replicas.py, which gives the project to somebody new afterwards and
-- starts this program again on both disks to read what Main selects.
const SIZE int = 4 * std.fs.WINDOW

-- Each page starts with its own number, so no two pages are equal.
fn write s ref std.fs.Session, name str, salt int, id std.fs.RequestId -> std.fs.FileInfo = {
  use std.fs
  let f = fs_client.opened s name fs.WRITE (fs.any ())
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  for w in 0..SIZE / fs.WINDOW {
    for p in 0..fs.WINDOW / 4096 { store data (p * 4096) (salt * SIZE + w * fs.WINDOW + p * 4096) }
    let status, _ = fs.writememory s f (w * fs.WINDOW) (clone mem) fs.WINDOW
    assert status == fs.Ok
  }
  let saved = fs.close s f fs.SYNC id
  assert saved.status == fs.Ok
  saved.info
}

-- Every page of the last save, or false on a disk without one.
fn whole s ref std.fs.Session, salt int -> bool = {
  use std.fs
  let f = fs.open s "Weather" fs.READ (fs.any ())
  if f.status == fs.Missing then return false
  assert f.status == fs.Ok && load int f.info.descriptor 8 == SIZE
  for p in 0..SIZE / 4096 {
    var word = arr 8 byte
    let status, n = fs.read s f.file (p * 4096) word
    assert status == fs.Ok && n == 8 && load int word 0 == salt * SIZE + p * 4096
  }
  assert (fs.close s f.file 0 (fs_client.noid ())).status == fs.Ok
  true
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  var trunk = replica_weather.branch root replica_weather.MAIN
  if whole trunk 100 then {
    print "replica: Main can be read\n"
    return
  }
  write trunk "Weather" 1 (fs_client.id 1)
  let status, start = fs.revision trunk
  assert status == fs.Ok
  for i in 0..36 {
    let n = 10 + 4 * i
    let made = replica_weather.store (ref s) "Scratch" start (fs.any ()) fs.SYNC (fs_client.id (u64 n))
    var scratch = replica_weather.branch root made.file
    write scratch "Weather" (2 + i) (fs_client.id (u64 (n + 1)))
    drop scratch
    let entry = fs.open s "Scratch" fs.READ (fs.any ())
    assert entry.status == fs.Ok && (fs.delete s entry.file (fs_client.id (u64 (n + 2)))).status == fs.Ok
    assert (fs.close s entry.file 0 (fs_client.noid ())).status == fs.Ok
  }
  fs_peer_left.author (write trunk "Weather" 100 (fs_client.id 2))
  print "replica: part 0 done\n"
}
