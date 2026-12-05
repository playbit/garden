-- A large file makes both OPEN verification and CLOSE preparation yield.
-- Retirement must leave the active slot reserved until the request returns.
fn request owner int, op int, file std.fs.Token, mode int, number u64 -> std.fs.Reply = {
  use std.fs
  var q = fs.Request { op = op, file = file, mode = mode, request = fs.RequestId { 1, number } }
  if op == fs.OPEN then {
    q.expected = fs.any ()
    q.path = "note"
  }
  if op == fs.GET || op == fs.MAP then q.count = 1
  var scope = 0
  var gate = sys.fs.membership.journal.Gate { }
  sys.fs.handle owner 1 scope q "" gate
}

fn pending owner int, op int, file std.fs.Token -> std.fs.Status = {
  let reply = request owner op file (if op == std.fs.CLOSE then std.fs.SYNC else std.fs.READ) 2
  reply.status
}

fn retire owner int, slot int, op int, file std.fs.Token = {
  use sys.fs
  let worker = spawn coro pending owner op file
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

fn iteratorread op int = {
  use std.fs
  let list = request 5 fs.LIST (fs.any ()) 0 0
  assert list.status == fs.Ok
  let next = request 5 fs.NEXT list.file 0 0
  assert next.status == fs.Ok
  let file = sys.fs.slot 5 next.file
  assert file >= 0 && !sys.fs.files[file].verified
  retire 5 file op next.file
}

-- Map an already verified file, retire the session during its copy, then
-- release the lease on the final worker notice.
fn sessionlease = {
  use sys.fs sys.fs.membership.journal
  var table = fs.Sessions { }
  var custody = journal.Custody { }
  let notify, done = channel int fs.SESSIONS
  let client, inbox = channel std.fs.Request
  let out, replies = channel std.fs.Reply 1
  fs.admit table custody std.fs.Attach { rx = inbox, tx = out, acknowledge = true, scope = 1 } std.fs.Ok false (clone notify) (clone done)
  let admission = try recv replies
  assert admission.status == std.fs.Ok
  try send client std.fs.Request { op = std.fs.OPEN, path = "note", mode = std.fs.READ }
  let opened = try recv replies
  assert opened.status == std.fs.Ok
  try send client std.fs.Request { op = std.fs.MAP, file = opened.file }
  yield ()
  select {
    recv replies _ => panic "whole-file map finished without yielding"
    default => { }
  }
  fs.leases[0].bound = true
  journal.current.pinned = true
  fs.sweep table custody
  assert fs.leases[0].owner == 1 && fs.leases[0].phase == fs.Retired && !fs.authorized 1
  var refused = try recv replies
  assert refused.status == std.fs.Denied
  if let _ = refused.memory then panic "retired map returned a Memory"
  let slot = try recv done
  assert slot == 0 && fs.finish table slot == 0 && fs.leases[0].owner == 0
  drop client
}

global preparing bool
global permitted bool

fn preparetransfer size int -> sys.fs.blobs.Status = {
  preparing = true
  (sys.fs.transfer.finishdraft size 1 2 "" { permitted }).status
}

fn retiretransfer = {
  use sys.fs
  let size = 2 * fs.blobs.EXTENT + 1
  assert recordedit fs.transfer.FETCH_SLOT (fs.blobs.HEADER + size - 1) "x" == 0
  permitted = true
  let worker = spawn coro preparetransfer size
  while !preparing { yield () }
  permitted = false
  assert try await worker == fs.blobs.Busy
  assert !fs.blobs.stage.active
  let retry = fs.transfer.finishdraft size 1 2 "" { true }
  assert retry.status == fs.blobs.Ok && (fs.blobs.pin retry.pin.id).status == fs.blobs.Ok
}

fn main = {
  use std.fs
  let _, root = channel fs.Attach
  var m = sys.fs.Mount { root = root, first = 2, last = 100 }
  sys.fs.initialize m
  let first = request 1 fs.OPEN (fs.any ()) fs.WRITE 0
  assert first.status == fs.Ok
  let size = sys.fs.blobs.EXTENT + 1
  let written = sys.fs.writeat (sys.fs.slot 1 first.file) size "x"
  assert written.status == fs.Ok
  let published = request 1 fs.CLOSE first.file fs.SYNC 1
  assert published.status == fs.Ok
  let draft = request 2 fs.OPEN (fs.any ()) fs.WRITE 0
  assert draft.status == fs.Ok
  let slot = sys.fs.slot 2 draft.file
  let edited = sys.fs.writeat slot size "y"
  assert edited.status == fs.Ok
  retire 2 slot fs.CLOSE draft.file
  retire 3 0 fs.OPEN (fs.any ())
  for n in 0..3 { iteratorread (if n == 0 then fs.GET else if n == 1 then fs.MAP else fs.RETAIN) }
  retiretransfer ()
  sessionlease ()
  print "fs: retired hashing reads and writes released their own slots\n"
}
