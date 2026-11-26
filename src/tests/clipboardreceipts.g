-- A reader parked with an old promise cannot hold up acknowledgment of a
-- successful replacement, whether the session is local or the Mac confirms.
fn suspendreader bus ref clipboardsnapshots.Bus, reader ref std.clipboard.Link, owner ref std.clipboard.Link = {
  let h = std.clipboard.Head { op = std.clipboard.IMPORT, request = 41 }
  clipboardsnapshots.input bus 3 (std.clipboard.packet h (encode (u64 0)))
  let offer = clipboardcommit.candidate reader
  let q = std.clipboard.Head { op = std.clipboard.READ, request = 42, offer = offer.offer }
  clipboardsnapshots.input bus 3 (std.clipboard.packet q "")
  let pending = try recv owner.inbox
  assert pending[0] == std.clipboard.READ
  for i in 0..8 { assert std.clipboard.emit reader std.clipboard.Head { } "earlier reply" }
}

fn resumereader reader ref std.clipboard.Link = {
  for i in 0..8 {
    let data = try recv reader.inbox
    assert std.ap.equal data[std.clipboard.HEADER..data.len] "earlier reply"
  }
  clipboardcommit.result reader 42 std.clipboard.STALE
}

fn wake tx wchan bool -> int = {
  try send tx true
  0
}

-- Completing the send makes the old writer runnable. Retire its slot
-- before it resumes, then exercise both orders in which the new writer
-- and the retiring writer can reach the shared queue.
fn recycle immediate bool = {
  let ports = ref clipboardsnapshots.peers
  let old, oldin = channel arr byte
  ports[4].tx = Some old
  let q = std.clipboard.Head { request = 97, offer = 31 }
  sys.clipboard.receipt ports 4 q std.clipboard.OK
  let signal, barrier = channel bool
  let start = go wake (clone signal)
  let first = try recv barrier
  assert sys.clipboard.outboxes[4].busy
  let final = try recv oldin
  assert final[0] == std.clipboard.DONE
  sys.clipboard.disconnect ports 4
  let fresh, freshin = channel arr byte
  ports[4].tx = Some fresh
  let next = std.clipboard.Head { request = 98, offer = 41 }
  if immediate then sys.clipboard.receipt ports 4 next std.clipboard.OK
  let check = go wake (clone signal)
  let second = try recv barrier
  assert sys.clipboard.outboxes[4].count == (if immediate then 1 else 0) && sys.clipboard.outboxes[4].busy == immediate
  if !immediate then sys.clipboard.receipt ports 4 next std.clipboard.OK
  let actual = try recv freshin
  let h = std.clipboard.header actual
  assert h.op == std.clipboard.DONE && h.request == next.request && h.offer == next.offer
  let drain = go wake signal
  let empty = try recv barrier
  assert sys.clipboard.outboxes[4].count == 0 && !sys.clipboard.outboxes[4].busy
  sys.clipboard.disconnect ports 4
}

-- A nearly full prior owner's outbox still has to hold both its own
-- release and its publication receipt. A further unrelated publication
-- gets its OK now and the old owner gets the final release upon draining.
fn main = {
  let tx, rx = channel clipboardsnapshots.Frame 1
  let ack, ready = channel bool 1
  let worker = go clipboardsnapshots.dispatch rx ack
  var bus = clipboardsnapshots.Bus { tx = tx, ready = ready }
  let a, b = channel arr byte 8
  let c, d = channel arr byte 8
  let e, f = channel arr byte 8
  let g, j = channel arr byte 8
  var host = std.clipboard.Link { out = clone a, inbox = b }
  var one = std.clipboard.Link { out = clone c, inbox = d }
  var two = std.clipboard.Link { out = clone e, inbox = f }
  var reader = std.clipboard.Link { out = clone g, inbox = j }
  clipboardsnapshots.peers[1].tx = Some c
  clipboardsnapshots.peers[2].tx = Some e
  clipboardsnapshots.peers[3].tx = Some g
  clipboardcommit.publish (ref bus) 1 1 11
  clipboardcommit.result (ref one) 1 std.clipboard.OK
  suspendreader (ref bus) (ref reader) (ref one)
  clipboardcommit.publish (ref bus) 2 2 22
  clipboardcommit.result (ref two) 2 std.clipboard.OK
  let first = try recv one.inbox
  assert first[0] == std.clipboard.RELEASE
  resumereader (ref reader)
  suspendreader (ref bus) (ref reader) (ref two)
  clipboardsnapshots.peers[0].tx = Some a
  clipboardcommit.publish (ref bus) 1 3 33
  let staged = clipboardcommit.candidate (ref host)
  clipboardcommit.finish (ref bus) staged std.clipboard.OK
  clipboardcommit.result (ref one) 3 std.clipboard.OK
  let second = try recv two.inbox
  assert second[0] == std.clipboard.RELEASE
  clipboardcommit.read (ref bus) (ref host) (ref one) 1 staged.offer 33
  resumereader (ref reader)
  clipboardsnapshots.input (ref bus) 0 ""
  for i in 0..8 { assert std.clipboard.emit (ref one) std.clipboard.Head { } "held" }
  for i in 0..9 { clipboardcommit.publish (ref bus) 1 (u32 (50 + i)) (u64 (60 + i)) }
  assert sys.clipboard.outboxes[1].count == sys.clipboard.CONTROLS
  clipboardcommit.publish (ref bus) 2 70 71
  clipboardcommit.result (ref two) 70 std.clipboard.OK
  for i in 0..8 {
    let held = try recv one.inbox
    assert std.ap.equal held[std.clipboard.HEADER..held.len] "held"
  }
  for i in 0..9 {
    let release = try recv one.inbox
    assert release[0] == std.clipboard.RELEASE && (std.clipboard.header release).offer == (if i == 0 then u64 33 else u64 (59 + i))
    clipboardcommit.result (ref one) (u32 (50 + i)) std.clipboard.OK
  }
  let last = try recv one.inbox
  assert last[0] == std.clipboard.RELEASE && (std.clipboard.header last).offer == 68
  recycle false
  recycle true
  print "clipboard receipts: local and native replacements completed while an old reader was paused\n"
}
