-- Two real sessions. The observer publishes while a sparse close is hashing.
-- In the second round it claims the same receipt before the slow writer.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var observer = fs_client.connected root
  for round in 0..2 {
    var writer = fs_client.connected root
    let number = u64 (3 * round + 1)
    let file = fs_client.opened writer (if round == 0 then "large" else "loser") fs.WRITE (fs.any ())
    fs_client.put writer file 1073741824 "x"
    let small = fs_client.opened observer (if round == 0 then "small" else "winner") fs.WRITE (fs.any ())
    fs_client.put observer small 0 "ok"
    if let sendclose = writer.tx then {
      try send sendclose fs.Request { op = fs.CLOSE, file = file, mode = fs.SYNC, request = fs_client.id number }
    } else panic "writer closed"
    let other = fs_client.closeok observer small fs.SYNC (if round == 0 then number + 1 else number)
    if let replies = writer.rx then {
      let slow = try recv replies
      if round == 0 then {
        assert slow.status == fs.Ok && slow.info.file > other.file
        print "fs: sparse close digest "
        blobs.hex slow.info.descriptor[32..64]
        print "\n"
      } else {
        assert slow.status == fs.Conflict
        assert (fs.recover observer (fs_client.id number)).info.file == other.file
        assert (fs.open observer "loser" fs.READ (fs.any ())).status == fs.Missing
      }
    } else panic "writer reply closed"
  }
  print "fs: concurrent closes preserved file IDs and receipts\n"
  checkmap observer
  checkconflicts root observer
}

-- The large body's first 64 extents were never written and have no block to
-- map. A read serves the body in ranges.
fn checkmap observer ref std.fs.Session = {
  use std.fs
  let large = fs_client.opened observer "large" fs.READ (fs.any ())
  let refused, _, bytes = fs.mapping observer large
  assert refused == fs.Invalid && bytes.len == 0
  var last = arr 1 byte
  let status, count = fs.read observer large 1073741824 last
  assert status == fs.Ok && count == 1 && sys.fs.blobs.same last "x"
  assert (fs.close observer large 0 (fs_client.noid ())).status == fs.Ok
  print "fs: sparse body refused at the map and read in ranges\n"
}

-- A conflict known before CLOSE must reply without walking the large draft.
fn checkconflicts root ref std.fs.Root, observer ref std.fs.Session = {
  use std.fs
  let probe = fs_client.opened observer "small" fs.READ (fs.any ())
  for round in 0..2 {
    let path = if round == 0 then "small" else "occupied"
    let mode = if round == 0 then fs.WRITE else fs.WRITE + fs.EXCLUSIVE
    var stale = fs_client.connected root
    let file = fs_client.opened stale path mode (fs.any ())
    fs_client.put stale file 1073741824 "x"
    let winner = fs_client.opened observer path fs.WRITE (fs.any ())
    fs_client.put observer winner 0 "new"
    let _ = fs_client.closeok observer winner fs.SYNC (u64 (10 + round))
    if let tx = stale.tx then if let rx = stale.rx then {
      try send tx fs.Request { op = fs.CLOSE, file = file, mode = fs.SYNC, request = fs_client.id (u64 (20 + round)) }
      for _ in 0..4 { assert (fs.info observer probe).status == fs.Ok }
      select {
        recv rx result => assert (try result).status == (if round == 0 then fs.Conflict else fs.Occupied)
        default => panic "close hashed a known conflict"
      }
    } else panic "session closed"
  }
  print "fs: stale close and occupied exclusive close refused before hashing\n"
}
