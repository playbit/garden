-- What a branch costs on Garden's storage. KIND 0 is branches of one history
-- (GRDNFIL9), 1 the older fork of a whole project (GRDNBRN1) and 2 the same
-- saves on Main, with no other branch. Each step is one boot of one disk.
-- branches.py sets KIND and SAVES.
const KIND int = 0

const SAVES int = 64
const COUNT int = 32
const OLD int = 8
const LARGE int = 65536

global root std.fs.Root

fn exists key std.fs.Digest -> bool = {
  var probe = arr 8 byte
  recordread key 0 probe > 0
}

fn mark step int -> std.fs.Digest = {
  var bytes = arr 16 byte
  store bytes 0 (load u64 "measured" 0)
  store bytes 8 step
  sha256 bytes
}

fn micros start int -> int = (cpuTicks () - start) * 1000000 / cpuHz ()

fn number i int -> buffer 8 byte = {
  var out = buffer 8 byte
  push out 102
  push out (byte (48 + i / 10))
  push out (byte (48 + i % 10))
  out
}

fn show step int, what str, times ref buffer 512 int = {
  if times.len == 0 then return
  for i in 1..times.len {
    var j = i
    while j > 0 && times[j - 1] > times[j] {
      let t = times[j]
      times[j] = times[j - 1]
      times[j - 1] = t
      j = j - 1
    }
  }
  print "MEASURE step " step " " what " n " times.len " median " times[times.len / 2] " p95 " times[times.len * 95 / 100] " max " times[times.len - 1] "\n"
}

fn save s ref std.fs.Session, name str, size int, salt int = {
  use std.fs
  let f = fs_client.opened s name fs.WRITE (fs.any ())
  var data = arr 256 byte
  var pos = 0
  while pos < size {
    let n = if size - pos < data.len then size - pos else data.len
    for i in 0..n / 8 { store data (i * 8) (salt * 1000003 + (pos + i) * 7919 + 1) }
    fs_client.put s f pos data[0..n]
    pos = pos + n
  }
  assert (fs.close s f fs.SYNC (fs_client.id (u64 (10000 + salt)))).status == fs.Ok
}

fn seed s ref std.fs.Session = { for i in 0..SAVES { save s (number (i % 32)) 64 i } }

fn edits step int, size int = {
  var opens = buffer 512 int
  var saves = buffer 512 int
  if KIND == 0 then {
    var s = fs_client.connected (ref root)
    for i in 0..COUNT {
      use std.fs
      var name = number i
      name[0] = 98
      let id = fs.open s name fs.READ (fs.any ())
      assert id.status == fs.Ok && (fs.close s id.file 0 { }).status == fs.Ok
      let start = cpuTicks ()
      let status, v = fs.branch (ref root) id.info.file
      assert status == fs.Ok
      var theirs = try v
      push opens (micros start)
      let before = cpuTicks ()
      save theirs "f01" size (1000 * step + i)
      push saves (micros before)
      drop theirs
    }
  } else {
    var s = fs_client.connected (ref root)
    for i in 0..(if KIND == 1 then 1 else COUNT) {
      let before = cpuTicks ()
      save s "f01" size (1000 * step + i)
      push saves (micros before)
    }
  }
  show step "open a branch us" opens
  show step (if size == 64 then "save 64 B us" else "save 64 KiB us") saves
}

fn forks step int = {
  use std.fs
  var times = buffer 512 int
  var s = fs_client.connected (ref root)
  let main = fs.open s "Main" fs.READ (fs.any ())
  var bytes = arr 80 byte
  let status, n = fs.read s main.file 0 bytes
  assert status == fs.Ok
  for i in 0..COUNT {
    var name = number i
    name[0] = 98
    let start = cpuTicks ()
    let f = fs_client.opened s name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    fs_client.put s f 0 bytes[0..n]
    assert (fs.close s f fs.SYNC (fs_client.id (u64 (90000 + i)))).status == fs.Ok
    push times (micros start)
  }
  show step "fork us" times
}

-- 0 seed, 1 idle. A collection: 2 founded, 3 idle, 4 forks, 5 idle, 6 small
-- edits, 7 large edits, 8 idle. A plain project: 6, 7 and 8 only.
fn client port wchan std.fs.Attach, step int, finish wchan bool = {
  root = std.fs.Root { port }
  match step {
    0 => {
      var s = fs_client.connected (ref root)
      seed s
    }
    4 => forks step
    6 => edits step 64
    7 => edits step LARGE
    _ => { }
  }
  try send finish true
}

fn service m sys.fs.Mount -> int = {
  var mounted = m
  sys.fs.sessions mounted std.fs.Ok
  0
}

-- A project fork is one boot for each of its three steps, for OLD forks.
fn plan boot int -> int, int = {
  if KIND == 0 then return boot, 0
  if KIND == 2 then return (if boot < 2 then boot else boot + 4), 0
  if boot < 2 then return boot, 0
  return 4 + (boot - 2) % 4, 1 + (boot - 2) / 4
}

fn main = {
  use sys.fs
  var boot = 0
  while exists (mark boot) { boot = boot + 1 }
  let step, fork = plan boot
  let tx, rx = channel std.fs.Attach 1
  let first = 2 + boot * 100
  var m = fs.Mount { root = rx, filesystem = try decode arr 16 byte "measured-project", error = (if KIND == 0 && step >= 2 then fs.MOUNT_COLLECTION else fs.MOUNT_PROJECT), first = first, last = first + 99 }
  m.epoch[0] = u64 (boot + 1)
  var id = arr 16 byte
  id[0] = byte fork
  if fork != 0 && step != 4 then fs.branch.id = id
  let start = cpuTicks ()
  assert fs.restore m std.fs.Ok == std.fs.Ok
  if fork != 0 && step == 4 then fs_prefix_fork.create m id
  let took = micros start
  print "MEASURE step " step " mount us n 1 median " took " p95 " took " max " took "\n"
  let worker = spawn coro service m
  let finish, ended = channel bool 1
  let _ = try spawn cell client (clone tx) (if KIND == 1 && step == 4 then 9 else step) finish
  assert try recv ended
  assert fs.membership.journal.write (mark boot) "measured" true == std.fs.Ok
  print "MEASURE step " step " records " fs.history.len "\n"
  drop worker
}
