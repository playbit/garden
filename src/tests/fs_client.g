fn connected root ref std.fs.Root -> std.fs.Session = {
  let status, grant = std.fs.session root
  assert status == std.fs.Ok
  try grant
}

fn admissions root ref std.fs.Root = {
  var peers = arr fs_wait.OTHERS opt std.fs.Session
  for i in 0..peers.len { peers[i] = Some (connected root) }
  let status, extra = std.fs.session root
  assert status == std.fs.Full
  if let _ = extra then panic "excess session"
}

fn id n u64 -> std.fs.RequestId = std.fs.RequestId { 17, n }
fn noid -> std.fs.RequestId = std.fs.RequestId { }

global shared std.fs.Session

fn firstopen -> std.fs.Status = (std.fs.open (ref shared) "note" std.fs.READ (std.fs.any ())).status

-- Hold the service's actual OPEN reply while the caller waits. Abandon
-- more opens than there are handle slots, reconnecting after each one.
fn canceledopen root ref std.fs.Root = {
  for _ in 0..17 {
    use std.fs
    var s = connected root
    let held = s.rx
    let replies = try held
    let deliver, delayed = channel fs.Reply 1
    s.rx = Some delayed
    shared = s
    let first = spawn coro firstopen
    let pending = try recv replies
    assert pending.status == fs.Ok && pending.info.file != 0
    assert (fs.open (ref shared) "second" fs.READ (fs.any ())).status == fs.Busy
    drop first
    if let _ = recv replies then panic "request on retired session"
    assert !send deliver pending
    assert (fs.open (ref shared) "second" fs.READ (fs.any ())).status == fs.Offline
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
  use std.fs sys.fs.blobs
  var bytes = arr 64 byte
  for i in 0..bytes.len { bytes[i] = 255 }
  let status, n = fs.read s f 0 bytes
  assert status == fs.Ok && blobs.same bytes[0..n] expected
  let eof, end = fs.read s f 9223372036854775807 bytes
  assert eof == fs.Ok && end == 0
  assert blobs.same bytes[0..n] expected
  for i in n..bytes.len { assert bytes[i] == 255 }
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
  use std.fs
  let f = opened s name fs.READ (fs.any ())
  reads s f expected
  assert (fs.close s f 0 (noid ())).status == fs.Ok
}

-- The spawned loader's only filesystem authority is its payload session.
fn loader grant std.fs.Session, done wchan bool = {
  use std.fs
  var s = grant
  assert (fs.open s "note" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.recover s (id 1)).status == fs.Denied
  let mapped, _, bytes = fs.mappayload s
  assert mapped == fs.Ok
  try send done (sys.fs.blobs.same bytes "old")
}

fn abandon grant std.fs.Session, ready wchan std.fs.Token = {
  var s = grant
  let w = opened s "note" std.fs.WRITE (std.fs.any ())
  put s w 0 "abandoned"
  try send ready w
}

fn revisions root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let old = save s "note" "old" 1
  let reader = opened s "note" fs.READ (fs.any ())
  let held, _, mapped = fs.mapping s reader
  if held == fs.Ok then {
    var writerport = connected root
    let writer = opened (ref writerport) "note" fs.WRITE old.revision
    put (ref writerport) writer 0 "n"
    let between = opened s "note" fs.READ (fs.any ())
    reads s between "old"
    put (ref writerport) writer 1 "ew"
    assert (fs.close (ref writerport) writer 3 (id 2)).status == fs.Invalid
    assert (fs.close s reader fs.SYNC (noid ())).status == fs.Invalid
    if let tx = writerport.tx then {
      try send tx fs.Request { op = fs.CLOSE, file = writer, mode = fs.SYNC, request = id 2 }
    } else panic "expected a writer session"
    drop writerport
    assert fs.wait s fs.FileRef { old.filesystem, old.file } old.revision == fs.Ok
    let receipt = fs.recover s (id 2)
    assert receipt.status == fs.Ok
    let fresh = receipt.info
    var hex = arr 64 byte
    for i in 0..32 {
      let b = int old.blob[i]
      hex[2 * i] = "0123456789abcdef"[b / 16]
      hex[2 * i + 1] = "0123456789abcdef"[b % 16]
    }
    print "fs: old descriptor " hex[0..64] "\n"
    assert fresh.file == old.file && !fs.same fresh.revision old.revision
    assert load int fresh.descriptor 16 == load int old.descriptor 16
    assert sys.fs.blobs.same fresh.descriptor[32..64] (sha256 "new")
    body s "note" "new"
    reads s reader "old"
    reads s between "old"
    assert sys.fs.blobs.same mapped "old"
    let status, pinned = fs.pin root old.blob
    assert status == fs.Ok
    let grant = try pinned
    let notify, done = channel bool 1
    let _ = try spawn cell loader grant notify
    assert try recv done
    assert (fs.close s reader 0 (noid ())).status == fs.Ok
    assert (fs.close s between 0 (noid ())).status == fs.Ok
    let after = save s "note" "later" 8
    assert after.file == old.file && after.revision.serial > fresh.revision.serial
    let replay = fs.recover s (id 2)
    assert replay.status == fs.Ok && sys.fs.blobs.same replay.info.blob fresh.blob
    let current = save s "note" "new" 9
    assert current.revision.serial > after.revision.serial
  } else panic "missing old body"
  print "fs: pinned readers, mapped old, new binding and isolated payload loader\n"
}

fn races s ref std.fs.Session = {
  use std.fs
  let exclusive = fs.WRITE + fs.EXCLUSIVE
  let first = opened s "empty" exclusive (fs.any ())
  let second = opened s "empty" exclusive (fs.any ())
  let empty = closeok s second fs.SYNC 3
  let replay = fs.close s second fs.SYNC (id 3)
  assert replay.status == fs.Ok && fs.same replay.info.revision empty.revision
  assert (fs.close s { } fs.SYNC (id 3)).status == fs.Stale
  assert (fs.close s first 0 (id 4)).status == fs.Occupied
  assert (fs.open s "empty" exclusive (fs.any ())).status == fs.Occupied
  assert load int empty.descriptor 8 == 0 && sys.fs.blobs.same empty.descriptor[32..64] (sha256 "")
  body s "empty" ""
  var a = opened s "append" fs.WRITE (fs.any ())
  put s a 3 "!"
  put s a 0 "a"
  let base = closeok s a 0 5
  body s "append" "a\0\0!"
  a = opened s "append" fs.WRITE base.revision
  let b = opened s "append" fs.WRITE base.revision
  put s a 0 "a\0\0!A"
  put s b 0 "a\0\0!B"
  let won = closeok s a 0 6
  assert won.file == base.file
  assert (fs.close s b fs.SYNC (id 7)).status == fs.Conflict
  assert (fs.open s "append" fs.WRITE base.revision).status == fs.Conflict
  body s "append" "a\0\0!A"
  a = opened s "note" fs.WRITE (fs.any ())
  put s a 0 "discard"
  let out, n = fs.write s a 9223372036854775807 "!"
  assert out == fs.Invalid && n == 0
  assert (fs.close s a fs.DISCARD (noid ())).status == fs.Ok
  assert (fs.info s a).status == fs.Stale
  body s "note" "new"
  print "fs: exclusive creation, empty blob, zero gaps, conditional appends, discard\n"
}

-- Each reboot or disconnected clone gets a fresh allocation interval.
-- A unique name and request number make the second birth in a lineage observable.
-- Reuse session slots after the child exits.
-- Across the service's restart this cell holds the note mapped whole, the
-- store's own blocks, which no service holds for it, and a range of it, a
-- Memory the old service made. That Memory keeps the old service's slot
-- taken, so the replacement waits for another.
fn main channelroot wchan std.fs.Attach = {
  use std.fs sys.fs.blobs
  var root = fs.Root { channelroot }
  let mounted, initial = fs.session (ref root)
  if mounted == fs.Damaged then {
    print "fs: damaged archive refused admission\n"
    return
  }
  assert mounted == fs.Ok
  var s = try initial
  var saved = fs.recover (ref s) (id 2)
  if saved.status == fs.Ok then {
    body (ref s) "note" "new"
    var first = fs.recover (ref s) (id 1)
    assert first.status == fs.Ok && first.info.file == saved.info.file
    assert first.info.revision.serial < saved.info.revision.serial && blobs.same first.info.descriptor[32..64] (sha256 "old")
    var previous = fs.open (ref s) "offline" fs.READ (fs.any ())
    let name = if previous.status == fs.Ok then "restart" else "offline"
    let number = if previous.status == fs.Ok then u64 51 else u64 50
    let added = save (ref s) name "replica" number
    let rev = added.revision
    print "fs: branch revision " rev.epoch[0] " " rev.epoch[1] " " rev.serial "\n"
    let divergent = fs.Token { first.info.revision.epoch, rev.serial }
    assert (fs.open (ref s) name fs.WRITE divergent).status == fs.Conflict
    let live = opened (ref s) name fs.READ rev
    assert (fs.info (ref s) fs.Token { divergent.epoch, live.serial }).status == fs.Stale
    print "fs: offline File ID " added.file " original " first.info.file "\n"
    let full = opened (ref s) "over-limit" fs.WRITE (fs.any ())
    assert (fs.close (ref s) full fs.SYNC (id 52)).status == fs.Full
    assert (fs.open (ref s) "over-limit" fs.READ (fs.any ())).status == fs.Missing
    body (ref s) name "replica"
    print "fs: SYNC reopened, historical receipt and exhausted birth interval verified\n"
    return
  }
  assert saved.status == fs.Missing
  let refused, missing = fs.pin (ref root) (arr 32 byte)
  assert refused == fs.Unavailable
  if let _ = missing then panic "missing pin"
  admissions (ref root)
  revisions (ref root) (ref s)
  canceledopen (ref root)
  races (ref s)
  let grant = connected (ref root)
  let notify, closed = channel fs.Token 1
  let _ = try spawn cell abandon grant notify
  let expired = try recv closed
  for _ in 0..12 {
    var other = connected (ref root)
    let f = opened (ref other) "note" fs.READ (fs.any ())
    assert (fs.info (ref s) f).status == fs.Stale
    assert (fs.info (ref other) expired).status == fs.Stale
  }
  body (ref s) "note" "new"
  let live = opened (ref s) "note" fs.READ (fs.any ())
  let held, _, bytes = fs.mapping (ref s) live
  var window = fs.maprange (ref s) live 0 3
  assert held == fs.Ok && window.status == fs.Ok && window.count == 3
  if let range = window.memory then {
    let copied = try map range
    let pending = opened (ref s) "note" fs.WRITE (fs.any ())
    put (ref s) pending 0 "partial"
    print "fs: waiting for service restart\n"
    let note = fs.info (ref s) live
    assert note.status == fs.Ok
    assert fs.wait (ref s) fs.FileRef { note.info.filesystem, note.info.file } note.info.revision == fs.Offline
    var reopened = connected (ref root)
    let later = opened (ref reopened) "note" fs.READ (fs.any ())
    assert (fs.info (ref reopened) pending).status == fs.Stale
    reads (ref reopened) later "new"
    var old = fs.recover (ref reopened) (id 1)
    assert old.status == fs.Ok && blobs.same old.info.descriptor[32..64] (sha256 "old")
    assert blobs.same bytes "new" && blobs.same copied[0..3] "new"
  } else panic "expected a range across restart"
  print "fs: replacement service reopened new, abandoned stage gone, power cut ready\n"
}
