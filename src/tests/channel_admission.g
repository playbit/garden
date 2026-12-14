-- run: channel_admission: ok

-- The same assertions run with direct queues and with Bedrock queues.
-- A failure wins its arm even without a taker. A writer clone is valid.
type Loop = rec reader opt rchan Loop, writer opt wchan Loop

fn self = {
  let tx, rx = channel Loop 1
  assert !send tx Loop { reader = Some (clone rx) }
  try send tx Loop { writer = Some (clone tx) }
  select {
    send tx Loop { reader = Some (clone rx) } ok => assert !ok
    recv rx _ => panic "skipped a terminal refusal"
  }
  var m = try recv rx
  let w = m.writer
  drop tx
  try send (try w) Loop { }
  let _ = try recv rx
}

-- A short record followed by full records must leave one whole slot
-- available after each pop, including at the wrap point.
fn sizes = {
  let tx, rx = channel arr byte 2
  var a = arr 4001 byte
  try send tx (copy "")
  for i in 1..7 {
    a[0] = byte i
    select {
      send tx (copy a[0..4000]) ok => try ok
      default => panic "partial buffer slot"
    }
    assert !send tx (copy a[0..4001])
    select {
      send tx (copy a[0..4001]) ok => assert !ok
      default => panic "oversize offer waited for room"
    }
    select {
      send tx (copy "") _ => panic "exceeded declared depth"
      default => { }
    }
    let prior = try recv rx
    if i == 1 then assert prior.len == 0 else assert prior.len == 4000 && int prior[0] == i - 1
  }
  drop tx
  assert (try recv rx)[0] == 6
  if let _ = recv rx then panic "oversize value queued"
  let out, input = channel arr byte 1
  select {
    send out (sys.fs.transfer.chunk 2048 a) ok => try ok
    default => panic "web body needs a waiting reader"
  }
  assert (try recv input).len == 2052
}

-- A packed slice carries its header and padding on the wire. Refusal
-- must still release the only writer, even when the tail did not fit.
type Packet = rec reply wchan int, body slice byte

fn packed = {
  let tx, rx = channel Packet 1
  var data = arr 3977 byte
  let last, check = channel int
  assert !send tx Packet { last, data }
  if let _ = recv check then panic "oversize packet retained its writer"
  let out, result = channel int 1
  try send tx Packet { out, data[0..3976] }
  let lost, closed = channel int
  select {
    recv rx value => {
      let packet = try value
      assert packet.body.len == 3976
      try send packet.reply 42
    }
    send tx Packet { lost, data } _ => panic "skipped earlier receiver"
  }
  if let _ = recv closed then panic "losing packet retained its writer"
  assert try recv result == 42
}

-- Both reservations cannot fit in the local buffer arena at once.
-- A full direct reservation cannot crowd out a later local-only pair.
fn depth = {
  let a, b = channel arr byte 16
  let deep, local = channel arr byte 17
  try send deep (copy "kept")
  assert (try recv local).len == 4
  let x, y = channel arr byte 16
  var data = arr 4000 byte
  for i in 0..16 {
    data[3999] = byte i
    try send a (copy data[0..4000])
    try send x (copy data[0..4000])
  }
  for i in 0..16 {
    assert int (try recv b)[3999] == i
    assert int (try recv y)[3999] == i
  }
}

type Many = rec
  a opt wchan int,
  b opt wchan int,
  c opt wchan int,
  d opt wchan int,
  e opt wchan int,
  f opt wchan int,
  g opt wchan int,
  h opt wchan int,
  i opt wchan int

fn attachments = {
  let tx, rx = channel Many 1
  let w, r = channel int 1
  let last, check = channel int
  assert !send tx Many { clone w, clone w, clone w, clone w, clone w, clone w, clone w, clone w, last }
  if let _ = recv check then panic "refusal kept a writer"
  try send tx Many { clone w, None, clone w, clone w, clone w, clone w, clone w, clone w, w }
  var first = try recv rx
  let sent = first.i
  try send (try sent) 7
  assert try recv r == 7
}

-- Both pairs are local by definition. Their endpoints cannot enter a
-- transferable queue, even when its reader is in this cell.
fn confined = {
  let tx, rx = channel int 17
  let out, input = channel wchan int 1
  assert !send out (clone tx)
  drop out
  if let _ = recv input then panic "deep writer crossed"
  for n in 0..17 { try send tx n }
  for n in 0..17 { assert try recv rx == n }
  let a, b = channel arr 4001 byte 1
  let give, take = channel rchan arr 4001 byte 1
  assert !send give (clone b)
  drop give
  if let _ = recv take then panic "large reader crossed"
  let data = arr 4001 byte
  try send a data
  assert (try recv b).len == 4001
}

type Job = rec m cap Memory, tx wchan int

fn choose rx rchan Job, other wchan int = {
  select {
    recv rx input => {
      let job = try input
      assert memsize job.m == 4096
      try send job.tx 42
    }
    send other 7 _ => panic "losing offer sent"
  }
}

-- The rights check can move both pairs into Bedrock in one operation.
-- Retrying the side offer must not withdraw the waiting gate receiver.
fn competing = {
  let out, gate = channel Job
  let side, take = channel int
  let t = spawn coro choose gate (clone side)
  yield ()
  let value = try memcreate 4096
  select {
    send out Job { value, clone side } ok => try ok
    default => panic "missing receiver"
  }
  assert try recv take == 42
  try await t
}

-- Promotion schedules a retry, but the deadline must still win at
-- yield, even when the next runnable task polls before the retry runs.
fn due gate rchan int, side wchan int, deadline MonoTime, done wchan int, id int = {
  select {
    until deadline => try send done id
    recv gate _ => panic "late delivery"
    send side 7 _ => panic "unexpected receiver"
  }
}

fn late sendto wchan int = {
  select {
    send sendto 1 ok => assert !ok
    default => { }
  }
}

-- A pause during setup can let either case complete on entry.
-- Only compare deadlines when both choices parked before either was due.
fn deadline_trial -> bool = {
  let out, gate = channel int
  let side, take = channel int
  let finished, results = channel int 2
  let limit = monotime () + 50ms
  let a = spawn coro due (clone gate) (clone side) limit (clone finished) 1
  let b = spawn coro due gate (clone side) (limit - 5ms) finished 2
  yield ()
  if monotime () >= limit - 5ms then {
    try await a
    try await b
    return false
  }
  let peer = spawn coro late out
  let jobs, pending = channel Job 1
  try send jobs Job { try memcreate 4096, side }
  while monotime () < limit { }
  yield ()
  try await peer
  assert try recv results == 2
  assert try recv results == 1
  try await a
  try await b
  drop pending
  drop take
  true
}

fn deadlines = {
  for _ in 0..4 { if deadline_trial () then return }
  panic "could not park both choices before the deadline"
}

fn main = {
  deadlines ()
  competing ()
  self ()
  sizes ()
  packed ()
  depth ()
  attachments ()
  confined ()
  print "channel_admission: ok\n"
}
