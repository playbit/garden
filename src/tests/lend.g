-- run: lend: ok
type Job = rec
  pixels cap Memory,
  lo int,
  hi int,
  reply wchan int

-- Only a second coroutine in the lending cell can release the worker.
fn release gate wchan int = { try send gate 1 }

fn paint rx rchan Job, gate rchan int = {
  let job = try recv rx
  assert try recv gate == 1
  let p = try map u32 job.pixels
  for i in job.lo..job.hi { p[i] = p[i] ^ 0x00FFFFFF }
  try send job.reply (job.hi - job.lo)
}

fn pixels = {
  let tx, rx = channel Job
  let goahead, gate = channel int
  let _ = try spawn cell paint rx gate
  let reply, result = channel int 1
  let m = try memcreate 4096
  let reader = clone m
  let live = map slice u32 reader
  {
    let p = try map u32 m
    p[8] = 0xAB123456
  }
  assert live[8] == 0xAB123456
  try send tx Job { lend m, 8, 10, reply }
  let t = spawn coro release goahead
  await m
  try await t
  assert try recv result == 2
  let p = try map u32 m
  assert p[7] == 0 && p[8] == 0xABEDCBA9 && p[9] == 0x00FFFFFF && p[10] == 0
  assert live[8] == p[8]
}

-- Both notices can arrive before either await. The READ clone stays READ.
type Two = rec a cap Memory, b cap Memory

fn early = {
  let tx, rx = channel Two 1
  let a = try memcreate 4096
  let b = clone a
  for i in 0..40 {
    try send tx Two { lend a, lend b }
    {
      let pair = try recv rx
      if let _ = map u32 pair.b then panic "writable clone"
      let p = try map u32 pair.a
      p[0] = u32 i
    }
    yield ()
    await b
    await a
    assert (map slice u32 b)[0] == u32 i
  }
}

fn refusals = {
  let tx, rx = channel Job
  drop rx
  let m = try memcreate 4096
  let reply, result = channel int
  assert !send tx Job { lend m, 0, 0, reply }
  await m
  assert (try map u32 m).len == 1024
  if let _ = recv result then panic "a failed move kept the writer"
}

-- Two full queues hold all 32 grants. Refusal of the next loan leaves
-- the original usable. Discarding both queues releases every waiter.
fn hold tx wchan cap Memory -> int = {
  let m = try memcreate 4096
  try send tx (lend m)
  await m
  memsize m
}

fn capacity = {
  let x, a = channel cap Memory 16
  let y, b = channel cap Memory 16
  var tasks = buffer 32 task int
  for _ in 0..16 {
    push tasks (spawn coro hold (clone x))
    push tasks (spawn coro hold (clone y))
  }
  yield ()
  let z, c = channel cap Memory 2
  try send z (try memcreate 8192)
  let m = try memcreate 4096
  assert !send z (lend m)
  await m
  let kept = try recv c
  assert memsize kept == 8192
  assert (try map u32 m).len == 1024
  drop a
  drop b
  for i in 0..32 { assert try await tasks[i] == 4096 }
  try send z (lend m)
  drop c
  await m
}

-- A posted RETURNED must reach its waiter during local handoffs.
fn echo rx rchan int, tx wchan int = { for i in rx { try send tx i } }

fn busy stop rchan int = {
  let sendto, rx = channel int
  let tx, answer = channel int
  let t = spawn coro echo rx tx
  var ready = false
  for i in 0..8 {
    try send sendto i
    assert try recv answer == i
    if select {
      recv stop n => try n
      default => 0
    } == 1 then {
      ready = true
      break
    }
  }
  if !ready then panic "starved return"
  drop sendto
  try await t
}

fn runnable = {
  let tx, rx = channel opt cap Memory 1
  let finish, stop = channel int 1
  let m = try memcreate 4096
  try send tx (Some (lend m))
  let t = spawn coro busy stop
  drop rx
  await m
  try send finish 1
  try await t
}

fn abandon = {
  let tx, rx = channel cap Memory 1
  for i in 0..40 {
    let m = try memcreate 4096
    let reader = clone m
    try send tx (lend m)
    drop m
    let borrowed = try recv rx
    {
      let p = try map u32 borrowed
      p[0] = u32 i
    }
    drop borrowed
    assert (map slice u32 reader)[0] == u32 i
  }
}

fn quit rx rchan cap Memory = {
  let m = try recv rx
  let p = try map u32 m
  p[0] = 41
  exit 0
}

-- A nondelegable grant cannot be forwarded, even with a ready
-- receiver. This refusal completes the case and returns the loan.
fn forward rx rchan cap Memory, out wchan cap Memory = {
  let m = try recv rx
  assert !send out (lend m)
  await m
  assert memsize m == 4096
  assert !send out m
  let grant = try recv rx
  select {
    send out grant ok => assert !ok
    default => panic "terminal refusal mistaken for backpressure"
  }
}

fn nondelegable = {
  let m = try memcreate 4096
  let tx, rx = channel cap Memory
  let _ = try spawn cell quit rx
  try send tx (lend m)
  await m
  assert (try map u32 m)[0] == 41
  let other, input = channel cap Memory
  let out, back = channel cap Memory
  let _ = try spawn cell forward input out
  try send other (lend m)
  await m
  try send other (lend m)
  if let _ = recv back then panic "borrower forwarded Memory"
  await m
  assert (try map u32 m)[0] == 41
}

type Envelope = rec loan cap Memory, stream wchan cap Memory
type Bundle = rec loan cap Memory, streams rchan wchan cap Memory

-- A borrowed grant can move locally. Neither a loan on that queue nor
-- passing its writer in another loan can move the grant through Bedrock.
fn buffered = {
  let offer, take = channel cap Memory 1
  let m = try memcreate 4096
  try send offer (lend m)
  let borrowed = try recv take
  let tx, rx = channel cap Memory 3
  try send tx (try memcreate 16384)
  try send tx borrowed
  let n = try memcreate 8192
  let outer, back = channel Envelope 1
  assert !send outer Envelope { lend n, clone tx }
  drop back
  await n
  let wrap, streams = channel wchan cap Memory 1
  try send wrap (clone tx)
  let bundles, inbox = channel Bundle 1
  assert !send bundles Bundle { lend n, clone streams }
  drop inbox
  await n
  let restored = try recv streams
  drop restored
  assert !send tx (lend n)
  await n
  {
    let first = try recv rx
    let second = try recv rx
    assert memsize first == 16384 && memsize second == 4096
  }
  await m
  try send tx (try memcreate 32768)
  try send tx (lend n)
  try send tx (lend m)
  drop tx
  {
    let first = try recv rx
    let second = try recv rx
    let third = try recv rx
    assert memsize first == 32768 && memsize second == 8192 && memsize third == 4096
  }
  await n
  await m
}

-- A reader cannot cross through its own queue. Check it before the
-- first move. After promotion the same offer fails at the send.
type Loop = rec m cap Memory, reader opt rchan Loop

fn own_reader = {
  let tx, rx = channel Loop 3
  try send tx Loop { try memcreate 4096, None }
  try send tx Loop { try memcreate 8192, Some (clone rx) }
  let m = try memcreate 16384
  assert !send tx Loop { lend m, None }
  await m
  {
    let v = try recv rx
    assert memsize v.m == 4096
  }
  {
    let v = try recv rx
    assert memsize v.m == 8192
  }
  try send tx Loop { lend m, None }
  assert !send tx Loop { try memcreate 8192, Some (clone rx) }
  drop tx
  {
    let v = try recv rx
    assert memsize v.m == 16384
  }
  if let _ = recv rx then panic "extra value"
  await m
}

fn move_next tx wchan cap Memory = { try send tx (try memcreate 8192) }

fn take_three rx rchan cap Memory = {
  {
    let v = try recv rx
    assert memsize v == 4096
  }
  {
    let v = try recv rx
    assert memsize v == 8192
  }
  {
    let v = try recv rx
    assert memsize v == 16384
  }
  if let _ = recv rx then panic "extra value"
}

-- Start full, with an ordinary sender parked ahead of the loan.
fn full promoted bool = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 16384
  if promoted then {
    try send tx (lend m)
    let grant = try recv rx
    drop grant
    await m
  }
  try send tx (try memcreate 4096)
  let t = spawn coro move_next (clone tx)
  yield ()
  let reader = spawn coro take_three rx
  try send tx (lend m)
  drop tx
  try await t
  try await reader
  await m
  assert memsize m == 16384
}

fn release_writer tx wchan wchan cap Memory = { drop tx }

-- A nondelegable loan prevents promotion. Retain the writer and retry
-- after returning the loan, just as with an ordinary send.
fn retry_writer = {
  let offer, take = channel cap Memory 1
  let m = try memcreate 4096
  try send offer (lend m)
  let tx, rx = channel cap Memory 1
  try send tx (try recv take)
  let outer, back = channel wchan cap Memory 1
  let _ = try spawn cell release_writer (clone outer)
  select {
    send outer (clone tx) ok => assert !ok
    default => panic "borrowed grant mistaken for backpressure"
  }
  {
    let loan = try recv rx
    assert memsize loan == 4096
  }
  await m
  select { send outer tx ok => try ok }
  let other = try recv back
  try send other m
  let first = try recv rx
  assert memsize first == 4096
}

-- Return the second loan first. Only its lender can release the first.
fn ordered rx rchan cap Memory, held rchan int = {
  let a = try recv rx
  {
    let b = try recv rx
    (try map u32 b)[0] = 2
  }
  assert try recv held == 1
  (try map u32 a)[0] = 1
}

fn simultaneous = {
  let tx, rx = channel cap Memory 2
  let signal, held = channel int
  let _ = try spawn cell ordered rx held
  let a = try memcreate 4096
  let b = try memcreate 4096
  try send tx (lend a)
  try send tx (lend b)
  await b
  assert (try map u32 b)[0] == 2
  try send signal 1
  await a
  assert (try map u32 a)[0] == 1
}

-- Withdrawal returns the loan without a borrower. A canceled await
-- still waits for the actual return before touching the mapping.
fn pending tx wchan cap Memory, done wchan int, accepted bool = {
  let m = try memcreate 4096
  assert send tx (lend m) == accepted
  await m
  try send done (int (try map u32 m)[0])
}

-- A poll wins first. Cancellation must preserve both the send result
-- and the outstanding loan until its borrower releases the grant.
fn cancel = {
  let tx, rx = channel cap Memory
  let done, result = channel int 1
  let t = spawn coro pending tx done false
  yield ()
  drop t
  if let _ = recv rx then panic "withdrawn loan reached a borrower"
  assert try recv result == 0
  let write, read = channel cap Memory
  let finish, finished = channel int 1
  let accepted = spawn coro pending write finish true
  yield ()
  select {
    recv read value => {
      let grant = try value
      drop accepted
      yield ()
      (try map u32 grant)[0] = 42
    }
    default => panic "waiting loan invisible"
  }
  assert try recv finished == 42
}

-- A clone attempt must end only this cell. The lender sees the value
-- written before the attempt, even when the child ends by a failed check.
fn duplicate rx rchan cap Memory = {
  let m = try recv rx
  let p = try map u32 m
  p[0] = 7
  let _ = clone m
  p[0] = 8
}

fn clone_denied = {
  let tx, rx = channel cap Memory
  let m = try memcreate 4096
  let _ = try spawn cell duplicate rx
  try send tx (lend m)
  await m
  assert (try map u32 m)[0] == 7
}

-- Nine present fields fit locally. Count even the endpoints which
-- do not have Bedrock capabilities yet.
type Many = rec
  m cap Memory,
  a opt wchan int,
  b opt wchan int,
  c opt wchan int,
  d opt wchan int,
  e opt wchan int,
  f opt wchan int,
  g opt wchan int,
  h opt wchan int

fn nine = {
  let tx, rx = channel Many 2
  let w, r = channel int 1
  try send tx Many { try memcreate 4096, clone w, clone w, clone w, clone w, clone w, clone w, clone w, w }
  let m = try memcreate 8192
  assert !send tx Many { lend m, None, None, None, None, None, None, None, None }
  await m
  {
    var first = try recv rx
    assert memsize first.m == 4096
    let last = if let h = first.h then h else panic "missing ninth attachment"
    try send last 7
    try send tx Many { try memcreate 12288, clone last, clone last, clone last, clone last, clone last, clone last, last, None }
  }
  assert try recv r == 7
  try send tx Many { lend m, None, None, None, None, None, None, None, None }
  let accepted = try recv rx
  assert memsize accepted.m == 12288
  drop rx
  await m
}

fn drop_bytes tx wchan wchan arr byte = { drop tx }

fn park_bytes tx wchan arr byte = {
  let bytes = arr 4096 byte
  assert !send tx (copy bytes[0..4096])
}

fn choose_bytes tx wchan arr byte, ready rchan int = {
  let bytes = arr 4096 byte
  select {
    send tx (copy bytes[0..4096]) ok => assert !ok
    recv ready _ => panic "missed terminal refusal"
  }
}

-- A byte array may fit locally but exceed the wire limit. Draining
-- or discarding it permits a fresh offer of the same endpoint.
-- A parked oversized offer never became part of the accepted FIFO.
-- Preparation can fail before Bedrock sees the closed destination.
fn oversized = {
  let tx, rx = channel arr byte 5
  let bytes = arr 4096 byte
  try send tx (copy bytes[0..4096])
  let outer, back = channel wchan arr byte 1
  let _ = try spawn cell drop_bytes (clone outer)
  assert !send outer (clone tx)
  select {
    send outer (clone tx) ok => assert !ok
    default => panic "waited for drain"
  }
  assert (try recv rx).len == 4096
  select { send outer tx ok => try ok }
  let w = try recv back
  try send w (copy bytes[0..4000])
  assert (try recv rx).len == 4000
  let orphan, unread = channel arr byte 5
  try send orphan (copy bytes[0..4096])
  drop unread
  select { send outer orphan ok => try ok }
  let closed = try recv back
  assert !send closed (copy bytes[0..1])
  let full_tx, kept = channel arr byte 5
  for n in 1..6 { try send full_tx (copy bytes[0..n]) }
  let blocked = spawn coro park_bytes (clone full_tx)
  let finish, ready = channel int 1
  let choosing = spawn coro choose_bytes (clone full_tx) ready
  yield ()
  try send outer full_tx
  try send finish 42
  let moved = try recv back
  drop moved
  for n in 1..6 { assert (try recv kept).len == n }
  try await blocked
  try await choosing
  drop back
  let last, local = channel arr byte 5
  try send last (copy bytes[0..4096])
  select {
    send outer last ok => assert !ok
    default => panic "missed closed channel"
  }
  assert (try recv local).len == 4096
}

fn send_second tx wchan int = { try send tx 2 }
fn release_reader_sender tx wchan rchan int = { drop tx }

-- The outer FIFO holds the only reader. Replay must copy the inner FIFO
-- even after that reader has left the local Channel record.
fn nested_reader = {
  let tx, rx = channel int 1
  try send tx 1
  let pending = spawn coro send_second tx
  yield ()
  let outer, readers = channel rchan int 1
  try send outer rx
  let _ = try spawn cell release_reader_sender outer
  let reader = try recv readers
  assert try recv reader == 1
  assert try recv reader == 2
  try await pending
}

fn main = {
  pixels ()
  early ()
  simultaneous ()
  cancel ()
  refusals ()
  capacity ()
  runnable ()
  abandon ()
  nondelegable ()
  buffered ()
  own_reader ()
  nested_reader ()
  nine ()
  oversized ()
  full false
  full true
  retry_writer ()
  clone_denied ()
  print "lend: ok\n"
}
