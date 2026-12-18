-- run: clipboard receipts: local and native replacements completed while an old reader was paused

-- A reader parked with an old promise cannot hold up acknowledgment of a
-- successful replacement, whether the session is local or the Mac confirms.
fn suspendreader bus ref clipboard_snapshots.Bus, reader ref std.clipboard.Link, owner ref std.clipboard.Link = {
  use std.clipboard
  let h = clipboard.Head { op = clipboard.IMPORT, request = 41 }
  clipboard_snapshots.input bus 3 (clipboard.packet h (encode (u64 0)))
  let offer = clipboard_commit.candidate reader
  let q = clipboard.Head { op = clipboard.READ, request = 42, offer = offer.offer }
  clipboard_snapshots.input bus 3 (clipboard.packet q "")
  let pending = try recv owner.inbox
  assert pending[0] == clipboard.READ
  for _ in 0..8 { assert clipboard.emit reader { } "earlier reply" }
}

fn resumereader reader ref std.clipboard.Link = {
  for _ in 0..8 {
    let data = try recv reader.inbox
    assert std.ap.equal data[std.clipboard.HEADER..data.len] "earlier reply"
  }
  clipboard_commit.result reader 42 std.clipboard.STALE
}

fn wake tx wchan bool -> int = {
  try send tx true
  0
}

-- Completing the send makes the old writer runnable. Retire its slot
-- before it resumes, then exercise both orders in which the new writer
-- and the retiring writer can reach the shared queue.
fn recycle immediate bool = {
  use sys.clipboard
  let ports = ref clipboard_snapshots.peers
  let old, oldin = channel arr byte
  ports[4].tx = Some old
  let q = std.clipboard.Head { request = 97, offer = 31 }
  clipboard.receipt ports 4 q std.clipboard.OK
  let signal, barrier = channel bool
  let _ = spawn coro wake (clone signal)
  let _ = try recv barrier
  assert clipboard.outboxes[4].busy
  let final = try recv oldin
  assert final[0] == std.clipboard.DONE
  clipboard.disconnect ports 4
  let fresh, freshin = channel arr byte
  ports[4].tx = Some fresh
  let next = std.clipboard.Head { request = 98, offer = 41 }
  if immediate then clipboard.receipt ports 4 next std.clipboard.OK
  let _ = spawn coro wake (clone signal)
  let _ = try recv barrier
  assert clipboard.outboxes[4].count == (if immediate then 1 else 0) && clipboard.outboxes[4].busy == immediate
  if !immediate then clipboard.receipt ports 4 next std.clipboard.OK
  let actual = try recv freshin
  let h = std.clipboard.header actual
  assert h.op == std.clipboard.DONE && h.request == next.request && h.offer == next.offer
  let _ = spawn coro wake signal
  let _ = try recv barrier
  assert clipboard.outboxes[4].count == 0 && !clipboard.outboxes[4].busy
  clipboard.disconnect ports 4
}

-- A nearly full prior owner's outbox still has to hold both its own
-- release and its publication receipt. A further unrelated publication
-- gets its OK now and the old owner gets the final release upon draining.
fn main = {
  use std.clipboard
  let tx, rx = channel clipboard_snapshots.Frame 1
  let ack, ready = channel bool 1
  let _ = spawn coro clipboard_snapshots.dispatch rx ack
  var bus = clipboard_snapshots.Bus { tx = tx, ready = ready }
  let a, b = channel arr byte 8
  let c, d = channel arr byte 8
  let e, f = channel arr byte 8
  let g, j = channel arr byte 8
  var host = clipboard.Link { out = clone a, inbox = b }
  var one = clipboard.Link { out = clone c, inbox = d }
  var two = clipboard.Link { out = clone e, inbox = f }
  var reader = clipboard.Link { out = clone g, inbox = j }
  clipboard_snapshots.peers[1].tx = Some c
  clipboard_snapshots.peers[2].tx = Some e
  clipboard_snapshots.peers[3].tx = Some g
  clipboard_commit.publish (ref bus) 1 1 11
  clipboard_commit.result (ref one) 1 clipboard.OK
  suspendreader (ref bus) (ref reader) (ref one)
  clipboard_commit.publish (ref bus) 2 2 22
  clipboard_commit.result (ref two) 2 clipboard.OK
  let first = try recv one.inbox
  assert first[0] == clipboard.RELEASE
  resumereader (ref reader)
  suspendreader (ref bus) (ref reader) (ref two)
  clipboard_snapshots.peers[0].tx = Some a
  clipboard_commit.publish (ref bus) 1 3 33
  let staged = clipboard_commit.candidate (ref host)
  clipboard_commit.finish (ref bus) staged clipboard.OK
  clipboard_commit.result (ref one) 3 clipboard.OK
  let second = try recv two.inbox
  assert second[0] == clipboard.RELEASE
  clipboard_commit.read (ref bus) (ref host) (ref one) 1 staged.offer 33
  resumereader (ref reader)
  clipboard_snapshots.input (ref bus) 0 ""
  for _ in 0..8 { assert clipboard.emit (ref one) { } "held" }
  for i in 0..9 { clipboard_commit.publish (ref bus) 1 (u32 (50 + i)) (u64 (60 + i)) }
  assert sys.clipboard.outboxes[1].count == sys.clipboard.CONTROLS
  clipboard_commit.publish (ref bus) 2 70 71
  clipboard_commit.result (ref two) 70 clipboard.OK
  for _ in 0..8 {
    let held = try recv one.inbox
    assert std.ap.equal held[clipboard.HEADER..held.len] "held"
  }
  for i in 0..9 {
    let release = try recv one.inbox
    assert release[0] == clipboard.RELEASE && (clipboard.header release).offer == (if i == 0 then u64 33 else u64 (59 + i))
    clipboard_commit.result (ref one) (u32 (50 + i)) clipboard.OK
  }
  let last = try recv one.inbox
  assert last[0] == clipboard.RELEASE && (clipboard.header last).offer == 68
  recycle false
  recycle true
  print "clipboard receipts: local and native replacements completed while an old reader was paused\n"
}
