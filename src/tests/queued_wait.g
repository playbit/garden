-- run: queued_wait: ok

fn canceled rx rchan cap Memory -> int = {
  if let _ = recv rx then panic "unexpected value"
  0
}

fn release tx wchan int, report wchan bool = {
  drop tx
  drop report
}

fn offer tx wchan int, report wchan bool = { try send report (send tx 1) }

fn borrower rx rchan cap Memory = {
  let a = try recv rx
  {
    let b = try recv rx
    std.time.sleep 10ms
    (try map u32 b)[0] = 2
  }
  (try map u32 a)[0] = 1
}

-- Fill the CQ while sixteen readers are parked. Drop the tasks
-- after Bedrock accepted the grants but before G dispatches them.
-- Leave less than one stash free in the 64 KiB channel arena.
-- No grant can be stashed until the local buffer goes away.
-- A sender completion, child start and end, and loan returns pass the unread grants.
-- Close wins before drop. Its completion needs a slot in the full CQ.
-- The report must reach its waiting receiver behind the unread grants.
fn main = {
  let tx, rx = channel cap Memory 16
  let m = try memcreate 4096
  try send tx (lend m)
  {
    let grant = try recv rx
    drop grant
  }
  await m
  let out, input = channel int
  let report, result = channel bool 1
  let _ = try spawn cell release (clone out) (clone report)
  let sender = spawn coro offer out report
  let hold, held = channel arr 4080 byte 16
  {
    var tasks = buffer 16 task int
    for _ in 0..16 { push tasks (spawn coro canceled (clone rx)) }
    yield ()
    for i in 0..16 { try send tx (try memcreate ((i + 1) * 4096)) }
  }
  drop input
  drop sender
  assert !try recv result
  if let _ = recv result then panic "report after closure"
  yield ()
  let deadline = monotime () + 10ms
  select { until deadline => { } }
  assert monotime () >= deadline
  let jobs, work = channel cap Memory 2
  let worker = try spawn cell borrower work
  let n = try memcreate 4096
  try send jobs (lend m)
  try send jobs (lend n)
  assert try await worker == 0
  await n
  await m
  assert (try map u32 n)[0] == 2 && (try map u32 m)[0] == 1
  select {
    recv rx value => {
      let first = try value
      assert memsize first == 4096
    }
    until 0 => panic "missed saved grant"
  }
  select {
    recv rx value => {
      let second = try value
      assert memsize second == 8192
    }
    default => panic "missed queued grant"
  }
  drop hold
  drop held
  for i in 2..16 {
    let got = try recv rx
    assert memsize got == (i + 1) * 4096
  }
  try send tx (try memcreate 4096)
  select {
    recv rx value => {
      let next = try value
      assert memsize next == 4096
    }
    until (monotime () + 1sec) => panic "stale receive credit"
  }
  print "queued_wait: ok\n"
}
