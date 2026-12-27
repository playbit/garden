-- One side of tests/fs-replica-timing.py. Two people take turns: each edits a
-- file of their own, and the other waits for it, reads it and checks it. The
-- test builds a seed, a left and a right program from this one.
const ROLE int = 0

-- Bytes in each edit, or 0 for 5, 32, 64 and 96 in turn.
const SIZE int = 0

const FLAGS int = std.fs.SYNC
const COUNT int = 64

-- Saves in each turn, one right after the other. The reader looks for the last.
const BURST int = 1

-- The reader's own save would make the record durable before its owner does.
const PAUSE Duration = 60ms

-- The test's filesystem owner reports this request to the link, which tells
-- the writer's side that the reader has checked the bytes.
fn verified s ref std.fs.Session = { let _ = std.fs.recover s std.fs.RequestId { 555, 1 } }

fn content k int -> buffer byte = {
  var out = buffer byte
  let n = if SIZE != 0 then SIZE else if k % 4 == 0 then 5 else 32 * (k % 4)
  for _ in 0..n { push out (byte (32 + k % 64)) }
  if n == 5 then store out 0 (load u32 "-480" 0)
  out
}

fn edit s ref std.fs.Session, file int, k int, start MonoTime, seen ref std.fs.Token = {
  use std.fs
  let home = fs_client.id 1
  let found = fs.lookup s file
  assert found.status == fs.Ok
  let f = fs.replace s fs.FileRef { found.info.filesystem, file } (copy seen)
  assert f.status == fs.Ok
  let bytes = content k
  var done = 0
  while done < bytes.len {
    let n = if bytes.len - done < fs.CHUNK then bytes.len - done else fs.CHUNK
    fs_client.put s f.file done bytes[done..done + n]
    done = done + n
  }
  let ready = monotime ()
  let saved = fs.close s f.file FLAGS fs.RequestId { home.client + u64 ROLE, u64 (500 + k) }
  let closed = monotime ()
  assert saved.status == fs.Ok
  seen = saved.info.revision
  assert (fs.close s found.file 0 (fs_client.noid ())).status == fs.Ok
  if (k + 1) % BURST == 0 then print "timing: edit " (k / BURST) " " (int start) " " (int ready) " " (int closed) "\n"
}

fn turn s ref std.fs.Session, file int, k int, seen ref std.fs.Token = {
  std.time.sleep PAUSE
  let start = monotime ()
  for i in 0..BURST { edit s file (k * BURST + i) start seen }
}

fn check s ref std.fs.Session, home arr 16 byte, file int, k int, seen ref std.fs.Token = {
  let expected = content (k * BURST + BURST - 1)
  loop {
    use std.fs
    assert fs.wait s fs.FileRef { home, file } (copy seen) == fs.Ok
    let woke = monotime ()
    let found = fs.lookup s file
    assert found.status == fs.Ok
    var bytes = arr 4096 byte
    var done = 0
    while done < expected.len {
      let status, n = fs.read s found.file done bytes
      assert status == fs.Ok && n > 0
      if !sys.fs.blobs.same bytes[0..n] expected[done..done + n] then break
      done = done + n
    }
    let checked = monotime ()
    if done == expected.len then verified s
    seen = found.info.revision
    assert (fs.close s found.file 0 (fs_client.noid ())).status == fs.Ok
    assert done == expected.len || BURST != 1
    if done == expected.len then {
      print "timing: read " k " " (int woke) " " (int checked) "\n"
      return
    }
  }
}

-- The pause lets both ends finish comparing, so the first edit starts from rest.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  if ROLE == 0 then {
    fs_client.save (ref s) "Weather" "project" 1
    assert (fs_client.save (ref s) "Weather/left" "Celsius" 2).file == 101
    let last = fs_client.save (ref s) "Weather/right" "Celsius" 3
    assert last.file == 102
    fs_peer_left.author last
    print "timing: done\n"
    return
  }
  let top = fs.lookup s 1
  assert top.status == fs.Ok
  let home = top.info.filesystem
  assert fs.wait s fs.FileRef { home, 102 } (fs.any ()) == fs.Ok
  let mine = fs.lookup s (100 + ROLE)
  let theirs = fs.lookup s (103 - ROLE)
  assert mine.status == fs.Ok && theirs.status == fs.Ok
  var own = mine.info.revision
  var other = theirs.info.revision
  std.time.sleep 2sec
  for k in 0..COUNT {
    if ROLE == 1 then turn (ref s) 101 k own
    check (ref s) home (103 - ROLE) k other
    if ROLE == 2 then turn (ref s) 102 k own
  }
  print "timing: done\n"
}
