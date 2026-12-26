-- Control only. Base and Next are immutable by convention in this test.
-- No ordinary file operation below pins the referenced history.
const FORKS int = 64

-- Drop the reply path before the CLOSE completes.
fn race root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  fs_client.save s "Base" "base" 6
  let draft = fs_client.save s "Draft" (sha256 "base") 1
  let target = fs_aliases.reference draft
  let stale = fs.replace s target draft.revision
  assert stale.status == fs.Ok
  fs_client.put s stale.file 0 (sha256 "stale")
  var writer = fs_client.connected root
  let next = fs.replace (ref writer) target draft.revision
  assert next.status == fs.Ok
  fs_client.put (ref writer) next.file 0 (sha256 "new")
  fs_wait.shared = fs_wait.reading root draft.file
  let woke, events = channel fs.Status 1
  let task = spawn coro fs_wait.sharing target draft.revision woke
  yield ()
  assert (fs.lookup (ref fs_wait.shared) draft.file).status == fs.Busy
  fs_client.save s "Main" (sha256 "base") 2
  select {
    recv events _ => panic "Main woke the Draft reader"
    default => { }
  }
  if let tx = writer.tx then {
    try send tx fs.Request { op = fs.CLOSE, file = next.file, mode = fs.SYNC, request = fs_client.id 3 }
  } else panic "missing writer"
  drop writer
  assert try recv events == fs.Ok
  try await task
  let saved = fs_atomic.saved s 3
  fs_moves.check s "Draft" saved (sha256 "new")
  assert (fs.close s stale.file fs.SYNC (fs_client.id 4)).status == fs.Conflict
  let source = fs_moves.reader s "Draft"
  let parent = fs.lookup s 1
  let renamed = fs.move s source parent "Anna" fs.EXCLUSIVE (fs_client.id 5)
  assert renamed.status == fs.Ok && fs_moves.samebody renamed.info saved
  fs_namespace.release s source.file
  fs_namespace.release s parent.file
  print "ordinary race passed\n"
}

fn branch i int -> arr 3 byte = {
  var name = arr 3 byte
  name[0] = "b"[0]
  name[1] = byte (48 + i / 10)
  name[2] = byte (48 + i % 10)
  name
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  let start = monotime ()
  var s = fs_client.connected (ref root)
  print "ordinary attach us " ((monotime () - start) / 1us) "\n"
  let first = fs.recover s (fs_client.id 1)
  if first.status == fs.Missing then {
    race (ref root) (ref s)
    return
  }
  assert first.status == fs.Ok
  let won = fs_atomic.saved (ref s) 3
  let renamed = fs_atomic.saved (ref s) 5
  assert first.info.file == won.file && fs_moves.samebody won renamed
  assert !fs.same won.revision renamed.revision
  assert (fs.recover s (fs_client.id 4)).status == fs.Missing
  fs_moves.missing (ref s) "Draft"
  fs_moves.check (ref s) "Anna" renamed (sha256 "new")
  let trunk = fs_atomic.saved (ref s) 2
  fs_client.body (ref s) "Base" "base"
  let advanced = fs.recover s (fs_client.id 81)
  if advanced.status == fs.Ok then {
    fs_moves.check (ref s) "Main" advanced.info (sha256 "next")
    fs_client.body (ref s) "Next" "next"
    fs_client.body (ref s) "b00" (sha256 "base")
    print "ordinary restart passed\n"
    return
  }
  assert advanced.status == fs.Missing
  fs_moves.check (ref s) "Main" trunk (sha256 "base")
  let payload = fs.recover s (fs_client.id 80)
  if payload.status == fs.Ok then {
    fs_moves.check (ref s) "Next" payload.info "next"
    let write = fs.replace (ref s) (fs_aliases.reference trunk) trunk.revision
    assert write.status == fs.Ok
    fs_client.put (ref s) write.file 0 (sha256 "next")
    fs_client.closeok (ref s) write.file fs.SYNC 81
    print "ordinary selection passed\n"
    blobs.stop ()
  }
  assert payload.status == fs.Missing
  fs_moves.missing (ref s) "Next"
  let last = fs.recover s (fs_client.id (u64 (FORKS + 9)))
  if last.status == fs.Missing then {
    var ticks = arr FORKS int
    for i in 0..FORKS {
      let name = branch i
      let t = cpuTicks ()
      fs_client.save (ref s) name (sha256 "base") (u64 (10 + i))
      ticks[i] = cpuTicks () - t
    }
    fs_wait_bench.report "ordinary SYNC create" ticks
    print "ordinary forks passed\n"
    blobs.stop ()
  }
  assert last.status == fs.Ok
  let initial = fs_atomic.saved (ref s) 6
  let before = monotime ()
  let iter = fs_moves.listing (ref s) (fs.any ())
  fs_moves.listed (ref s) iter "Anna" renamed
  fs_moves.listed (ref s) iter "Base" initial
  fs_moves.listed (ref s) iter "Main" trunk
  for i in 0..FORKS {
    let r = fs_namespace.entry (ref s) iter (branch i)
    fs_namespace.release (ref s) r.file
  }
  fs_moves.end (ref s) iter
  print "ordinary list us " ((monotime () - before) / 1us) "\n"
  for i in 0..FORKS { fs_client.body (ref s) (branch i) (sha256 "base") }
  fs_client.save (ref s) "Next" "next" 80
  print "ordinary bytes passed\n"
  blobs.stop ()
}
