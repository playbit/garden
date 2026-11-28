fn connected root ref std.fs.Root -> std.fs.Session = {
  let status, grant = std.fs.session root
  assert status == std.fs.Ok
  try grant
}

fn admissions root ref std.fs.Root = {
  var peers = arr 7 opt std.fs.Session
  for i in 0..7 { peers[i] = Some (connected root) }
  let status, extra = std.fs.session root
  assert status == std.fs.Full
  if let unexpected = extra then panic "excess session"
}

fn id n u64 -> std.fs.RequestId = std.fs.RequestId { 17, n }
fn noid -> std.fs.RequestId = std.fs.RequestId { }

global shared std.fs.Session

fn firstopen -> std.fs.Status = (std.fs.open (ref shared) "note" std.fs.READ (std.fs.any ())).status

-- Hold the service's actual OPEN reply while the caller waits. Abandon
-- more opens than there are handle slots, reconnecting after each one.
fn canceledopen root ref std.fs.Root = {
  for i in 0..17 {
    var s = connected root
    let held = s.rx
    let replies = try held
    let deliver, delayed = channel std.fs.Reply 1
    s.rx = Some delayed
    shared = s
    let first = go firstopen
    let pending = try recv replies
    assert pending.status == std.fs.Ok && pending.info.file != 0
    assert (std.fs.open (ref shared) "second" std.fs.READ (std.fs.any ())).status == std.fs.Busy
    drop first
    if let extra = recv replies then panic "request on retired session"
    assert !send deliver pending
    assert (std.fs.open (ref shared) "second" std.fs.READ (std.fs.any ())).status == std.fs.Offline
  }
}

fn opened s ref std.fs.Session, name str, mode int, base std.fs.Token -> std.fs.Token = {
  var r = std.fs.open s name mode base
  assert r.status == std.fs.Ok
  r.file
}

fn put s ref std.fs.Session, f std.fs.Token, offset int, data str = {
  let status, count = std.fs.write s f offset data
  assert status == std.fs.Ok && count == data.len
}

fn reads s ref std.fs.Session, f std.fs.Token, expected str = {
  var bytes = arr 64 byte
  let status, n = std.fs.read s f 0 bytes
  assert status == std.fs.Ok && sys.fs.blobs.same bytes[0..n] expected
  let eof, end = std.fs.read s f 9223372036854775807 bytes
  assert eof == std.fs.Ok && end == 0
}

fn closeok s ref std.fs.Session, f std.fs.Token, flags int, n u64 -> std.fs.FileInfo = {
  var result = std.fs.close s f flags (id n)
  assert result.status == std.fs.Ok
  result.info
}

fn save s ref std.fs.Session, name str, data str, n u64 -> std.fs.FileInfo = {
  let f = opened s name std.fs.WRITE (std.fs.any ())
  put s f 0 data
  closeok s f std.fs.SYNC n
}

fn body s ref std.fs.Session, name str, expected str = {
  let f = opened s name std.fs.READ (std.fs.any ())
  reads s f expected
  assert (std.fs.close s f 0 (noid ())).status == std.fs.Ok
}

-- The spawned loader's only filesystem authority is its payload session.
fn loader grant std.fs.Session, done wchan bool = {
  var s = grant
  assert (std.fs.open s "note" std.fs.READ (std.fs.any ())).status == std.fs.Denied
  assert (std.fs.recover s (id 1)).status == std.fs.Denied
  var reply = std.fs.mappayload s
  assert reply.status == std.fs.Ok
  if let memory = reply.memory then {
    let bytes = try map memory
    try send done (sys.fs.blobs.same bytes[0..3] "old")
  } else panic "missing payload memory"
}

fn abandon grant std.fs.Session, ready wchan std.fs.Token = {
  var s = grant
  let w = opened s "note" std.fs.WRITE (std.fs.any ())
  put s w 0 "abandoned"
  try send ready w
}

fn revisions root ref std.fs.Root, s ref std.fs.Session = {
  let old = save s "note" "old" 1
  let reader = opened s "note" std.fs.READ (std.fs.any ())
  var mapping = std.fs.mapping s reader
  assert mapping.status == std.fs.Ok
  if let memory = mapping.memory then {
    let mapped = try map memory
    var writerport = connected root
    let writer = opened (ref writerport) "note" std.fs.WRITE old.revision
    put (ref writerport) writer 0 "n"
    let between = opened s "note" std.fs.READ (std.fs.any ())
    reads s between "old"
    put (ref writerport) writer 1 "ew"
    assert (std.fs.close (ref writerport) writer 3 (id 2)).status == std.fs.Invalid
    assert (std.fs.close s reader std.fs.SYNC (noid ())).status == std.fs.Invalid
    if let tx = writerport.tx then {
      try send tx std.fs.Request { op = std.fs.CLOSE, file = writer, mode = std.fs.SYNC, request = id 2 }
    } else panic "expected a writer session"
    drop writerport
    var receipt = std.fs.recover s (id 2)
    while receipt.status == std.fs.Missing { receipt = std.fs.recover s (id 2) }
    assert receipt.status == std.fs.Ok
    let fresh = receipt.info
    var hex = arr 64 byte
    for i in 0..32 {
      let b = int old.blob[i]
      hex[2 * i] = "0123456789abcdef"[b / 16]
      hex[2 * i + 1] = "0123456789abcdef"[b % 16]
    }
    print "fs: old descriptor " hex[0..64] "\n"
    assert fresh.file == old.file && !std.fs.same fresh.revision old.revision
    assert load int fresh.descriptor 16 == load int old.descriptor 16
    assert sys.fs.blobs.same fresh.descriptor[32..64] (sha256 "new")
    body s "note" "new"
    reads s reader "old"
    reads s between "old"
    assert sys.fs.blobs.same mapped[0..3] "old"
    let status, pinned = std.fs.pin root old.blob
    assert status == std.fs.Ok
    let grant = try pinned
    let notify, done = channel bool 1
    let child = try spawn loader grant notify
    assert try recv done
    assert (std.fs.close s reader 0 (noid ())).status == std.fs.Ok
    assert (std.fs.close s between 0 (noid ())).status == std.fs.Ok
    let after = save s "note" "later" 8
    assert after.file == old.file && after.revision.serial > fresh.revision.serial
    let replay = std.fs.recover s (id 2)
    assert replay.status == std.fs.Ok && sys.fs.blobs.same replay.info.blob fresh.blob
    let current = save s "note" "new" 9
    assert current.revision.serial > after.revision.serial
  } else panic "missing old memory"
  print "fs: pinned readers, mapped old, new binding and isolated payload loader\n"
}

fn races s ref std.fs.Session = {
  let exclusive = std.fs.WRITE + std.fs.EXCLUSIVE
  let first = opened s "empty" exclusive (std.fs.any ())
  let second = opened s "empty" exclusive (std.fs.any ())
  let empty = closeok s second std.fs.SYNC 3
  let replay = std.fs.close s second std.fs.SYNC (id 3)
  assert replay.status == std.fs.Ok && std.fs.same replay.info.revision empty.revision
  assert (std.fs.close s std.fs.Token { } std.fs.SYNC (id 3)).status == std.fs.Stale
  assert (std.fs.close s first 0 (id 4)).status == std.fs.Occupied
  assert (std.fs.open s "empty" exclusive (std.fs.any ())).status == std.fs.Occupied
  assert load int empty.descriptor 8 == 0 && sys.fs.blobs.same empty.descriptor[32..64] (sha256 "")
  body s "empty" ""
  var a = opened s "append" std.fs.WRITE (std.fs.any ())
  put s a 3 "!"
  put s a 0 "a"
  let base = closeok s a 0 5
  body s "append" "a\0\0!"
  a = opened s "append" std.fs.WRITE base.revision
  let b = opened s "append" std.fs.WRITE base.revision
  put s a 0 "a\0\0!A"
  put s b 0 "a\0\0!B"
  let won = closeok s a 0 6
  assert won.file == base.file
  assert (std.fs.close s b std.fs.SYNC (id 7)).status == std.fs.Conflict
  assert (std.fs.open s "append" std.fs.WRITE base.revision).status == std.fs.Conflict
  body s "append" "a\0\0!A"
  a = opened s "note" std.fs.WRITE (std.fs.any ())
  put s a 0 "discard"
  let out, n = std.fs.write s a 9223372036854775807 "!"
  assert out == std.fs.Invalid && n == 0
  assert (std.fs.close s a std.fs.DISCARD (noid ())).status == std.fs.Ok
  assert (std.fs.info s a).status == std.fs.Stale
  body s "note" "new"
  print "fs: exclusive creation, empty blob, zero gaps, conditional appends, discard\n"
}

-- Each reboot or disconnected clone gets a fresh allocation interval.
-- A unique name and request number make the second birth in a lineage observable.
-- Reuse session slots after the child exits.
fn main = {
  let channelroot, unused = endpoint std.fs.Attach
  var root = std.fs.Root { channelroot }
  let mounted, initial = std.fs.session (ref root)
  if mounted == std.fs.Damaged then {
    print "fs: damaged archive refused admission\n"
    return
  }
  assert mounted == std.fs.Ok
  var s = try initial
  var saved = std.fs.recover (ref s) (id 2)
  if saved.status == std.fs.Ok then {
    body (ref s) "note" "new"
    var first = std.fs.recover (ref s) (id 1)
    assert first.status == std.fs.Ok && first.info.file == saved.info.file
    assert first.info.revision.serial < saved.info.revision.serial && sys.fs.blobs.same first.info.descriptor[32..64] (sha256 "old")
    var previous = std.fs.open (ref s) "offline" std.fs.READ (std.fs.any ())
    let name = if previous.status == std.fs.Ok then "restart" else "offline"
    let number = if previous.status == std.fs.Ok then u64 51 else u64 50
    let added = save (ref s) name "replica" number
    let rev = added.revision
    print "fs: branch revision " rev.epoch[0] " " rev.epoch[1] " " rev.serial "\n"
    let divergent = std.fs.Token { first.info.revision.epoch, rev.serial }
    assert (std.fs.open (ref s) name std.fs.WRITE divergent).status == std.fs.Conflict
    let live = opened (ref s) name std.fs.READ rev
    assert (std.fs.info (ref s) std.fs.Token { divergent.epoch, live.serial }).status == std.fs.Stale
    print "fs: offline File ID " added.file " original " first.info.file "\n"
    let full = opened (ref s) "over-limit" std.fs.WRITE (std.fs.any ())
    assert (std.fs.close (ref s) full std.fs.SYNC (id 52)).status == std.fs.Full
    assert (std.fs.open (ref s) "over-limit" std.fs.READ (std.fs.any ())).status == std.fs.Missing
    body (ref s) name "replica"
    print "fs: SYNC reopened, historical receipt and exhausted birth interval verified\n"
    return
  }
  assert saved.status == std.fs.Missing
  let refused, missing = std.fs.pin (ref root) (arr 32 byte)
  assert refused == std.fs.Unavailable
  if let unexpected = missing then panic "missing pin"
  admissions (ref root)
  revisions (ref root) (ref s)
  canceledopen (ref root)
  races (ref s)
  let grant = connected (ref root)
  let notify, closed = channel std.fs.Token 1
  let child = try spawn abandon grant notify
  let expired = try recv closed
  for i in 0..12 {
    var other = connected (ref root)
    let f = opened (ref other) "note" std.fs.READ (std.fs.any ())
    assert (std.fs.info (ref s) f).status == std.fs.Stale
    assert (std.fs.info (ref other) expired).status == std.fs.Stale
  }
  body (ref s) "note" "new"
  let live = opened (ref s) "note" std.fs.READ (std.fs.any ())
  var snapshot = std.fs.mapping (ref s) live
  if let memory = snapshot.memory then {
    let bytes = try map memory
    let pending = opened (ref s) "note" std.fs.WRITE (std.fs.any ())
    put (ref s) pending 0 "partial"
    print "fs: waiting for service restart\n"
    while (std.fs.info (ref s) pending).status == std.fs.Ok { }
    var reopened = connected (ref root)
    let later = opened (ref reopened) "note" std.fs.READ (std.fs.any ())
    assert (std.fs.info (ref reopened) pending).status == std.fs.Stale
    reads (ref reopened) later "new"
    var old = std.fs.recover (ref reopened) (id 1)
    assert old.status == std.fs.Ok && sys.fs.blobs.same old.info.descriptor[32..64] (sha256 "old")
    assert sys.fs.blobs.same bytes[0..3] "new"
  } else panic "expected a mapping across restart"
  print "fs: replacement service reopened new, abandoned stage gone, power cut ready\n"
}
