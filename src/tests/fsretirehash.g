-- A large file makes both OPEN verification and CLOSE preparation yield.
-- Retirement must leave the active slot reserved until the request returns.
fn open owner int, mode int -> std.fs.Reply = {
  var request = std.fs.Request { op = std.fs.OPEN, mode = mode, expected = std.fs.any (), path = "note" }
  var scope = 0
  var gate = sys.fs.membership.journal.Gate { }
  sys.fs.handle owner 1 scope request "" gate
}

fn close owner int, file std.fs.Token, number u64 -> std.fs.Reply = {
  use std.fs
  var scope = 0
  var request = fs.Request { op = fs.CLOSE, file = file, mode = fs.SYNC, request = fs.RequestId { 1, number } }
  var gate = sys.fs.membership.journal.Gate { }
  sys.fs.handle owner 1 scope request "" gate
}

fn opening -> std.fs.Status = {
  let reply = open 3 std.fs.READ
  reply.status
}

fn closing file std.fs.Token -> std.fs.Status = {
  let reply = close 2 file 2
  reply.status
}

fn retire owner int, slot int, worker task std.fs.Status = {
  use sys.fs
  for _ in 0..32 {
    if fs.files[slot].hashstate == fs.Hashing then break
    yield ()
  }
  assert fs.files[slot].owner == owner && fs.files[slot].hashstate == fs.Hashing
  fs.releasehandles owner
  assert fs.files[slot].hashstate == fs.Retired
  let next = fs.issue 4 0 std.fs.READ fs.history.len
  assert next >= 0 && next != slot
  let token = fs.files[next].token
  assert try await worker == std.fs.Denied
  assert fs.files[slot].owner == 0 && fs.slot 4 token == next && fs.history.len == 1
  assert fs.release next == std.fs.Ok
}

-- Cancel an idle mounted worker, then release the lease on its final notice.
fn sessionlease = {
  use sys.fs sys.fs.membership.journal
  var table = fs.Sessions { }
  var custody = journal.Custody { }
  let notify, done = channel int fs.SESSIONS
  let client, inbox = channel std.fs.Request 1
  let out, replies = channel std.fs.Reply 1
  fs.admit table custody std.fs.Attach { rx = inbox, tx = out, acknowledge = true, scope = 1 } std.fs.Ok false (clone notify) (clone done)
  let admission = try recv replies
  assert admission.status == std.fs.Ok
  fs.leases[0].bound = true
  journal.current.pinned = true
  fs.sweep table custody
  assert fs.leases[0].owner == 1 && fs.leases[0].retired && !fs.authorized 1
  let slot = try recv done
  assert slot == 0 && fs.finish table slot == 0 && fs.leases[0].owner == 0
  drop client
}

fn main = {
  use std.fs
  let _, root = channel fs.Attach
  var m = sys.fs.Mount { root = root, first = 2, last = 100 }
  sys.fs.initialize m
  let first = open 1 fs.WRITE
  assert first.status == fs.Ok
  let size = sys.fs.blobs.EXTENT + 1
  let written = sys.fs.writeat (sys.fs.slot 1 first.file) size "x"
  assert written.status == fs.Ok
  let published = close 1 first.file 1
  assert published.status == fs.Ok
  let draft = open 2 fs.WRITE
  assert draft.status == fs.Ok
  let slot = sys.fs.slot 2 draft.file
  let edited = sys.fs.writeat slot size "y"
  assert edited.status == fs.Ok
  retire 2 slot (go closing draft.file)
  retire 3 0 (go opening)
  sessionlease ()
  print "fs: retired hashing reads and writes released their own slots\n"
}
