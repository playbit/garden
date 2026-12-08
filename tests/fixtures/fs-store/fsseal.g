-- Two real sessions. The observer publishes while a sparse close is hashing.
-- In the second round it claims the same receipt before the slow writer.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var observer = fsclient.connected root
  for round in 0..2 {
    var writer = fsclient.connected root
    let number = u64 (3 * round + 1)
    let file = fsclient.opened writer (if round == 0 then "large" else "loser") fs.WRITE (fs.any ())
    fsclient.put writer file 1073741824 "x"
    let small = fsclient.opened observer (if round == 0 then "small" else "winner") fs.WRITE (fs.any ())
    fsclient.put observer small 0 "ok"
    if let sendclose = writer.tx then {
      try send sendclose fs.Request { op = fs.CLOSE, file = file, mode = fs.SYNC, request = fsclient.id number }
    } else panic "writer closed"
    let other = fsclient.closeok observer small fs.SYNC (if round == 0 then number + 1 else number)
    if let replies = writer.rx then {
      let slow = try recv replies
      if round == 0 then {
        assert slow.status == fs.Ok && slow.info.file > other.file
        print "fs: sparse close digest "
        blobs.hex slow.info.descriptor[32..64]
        print "\n"
      } else {
        assert slow.status == fs.Conflict
        assert (fs.recover observer (fsclient.id number)).info.file == other.file
        assert (fs.open observer "loser" fs.READ (fs.any ())).status == fs.Missing
      }
    } else panic "writer reply closed"
  }
  print "fs: concurrent closes preserved file IDs and receipts\n"
  checkopens root observer
  checkmap observer
  checkconflicts root observer
}

-- The large body's first 64 extents were never written and have no block to
-- map. A read serves the body in ranges.
fn checkmap observer ref std.fs.Session = {
  use std.fs
  let large = fsclient.opened observer "large" fs.READ (fs.any ())
  let refused, _, bytes = fs.mapping observer large
  assert refused == fs.Invalid && bytes.len == 0
  var last = arr 1 byte
  let status, count = fs.read observer large 1073741824 last
  assert status == fs.Ok && count == 1 && sys.fs.blobs.same last "x"
  assert (fs.close observer large 0 (fsclient.noid ())).status == fs.Ok
  print "fs: sparse body refused at the map and read in ranges\n"
}

-- The reply to a cheap request must arrive while the large OPEN still hashes.
fn checkopens root ref std.fs.Root, observer ref std.fs.Session = {
  use std.fs
  let small = fsclient.opened observer "small" fs.READ (fs.any ())
  for round in 0..2 {
    var opening = fsclient.connected root
    if let tx = opening.tx then if let rx = opening.rx then {
      let mode = if round == 0 then fs.READ else fs.WRITE
      try send tx fs.Request { op = fs.OPEN, file = fs.any (), path = "large", mode = mode, expected = fs.any () }
      assert (fs.info observer small).status == fs.Ok
      select {
        recv rx _ => panic "large open blocked the observer"
        default => { }
      }
      let opened = try recv rx
      assert opened.status == fs.Ok && load int opened.info.descriptor 8 == 1073741825
      try send tx fs.Request { op = fs.CLOSE, file = opened.file, mode = (if mode == fs.READ then 0 else fs.DISCARD) }
      let closed = try recv rx
      assert closed.status == fs.Ok
    } else panic "session closed"
  }
  print "fs: observer ran during read and write opens\n"
}

-- A conflict known before CLOSE must reply without walking the large draft.
fn checkconflicts root ref std.fs.Root, observer ref std.fs.Session = {
  use std.fs
  let probe = fsclient.opened observer "small" fs.READ (fs.any ())
  for round in 0..2 {
    let path = if round == 0 then "small" else "occupied"
    let mode = if round == 0 then fs.WRITE else fs.WRITE + fs.EXCLUSIVE
    var stale = fsclient.connected root
    let file = fsclient.opened stale path mode (fs.any ())
    fsclient.put stale file 1073741824 "x"
    let winner = fsclient.opened observer path fs.WRITE (fs.any ())
    fsclient.put observer winner 0 "new"
    let _ = fsclient.closeok observer winner fs.SYNC (u64 (10 + round))
    if let tx = stale.tx then if let rx = stale.rx then {
      try send tx fs.Request { op = fs.CLOSE, file = file, mode = fs.SYNC, request = fsclient.id (u64 (20 + round)) }
      for _ in 0..4 { assert (fs.info observer probe).status == fs.Ok }
      select {
        recv rx result => assert result.status == (if round == 0 then fs.Conflict else fs.Occupied)
        default => panic "close hashed a known conflict"
      }
    } else panic "session closed"
  }
  print "fs: stale close and occupied exclusive close refused before hashing\n"
}
