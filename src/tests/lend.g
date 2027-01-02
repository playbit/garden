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
  let child = try spawn cell paint rx gate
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
  assert try await child == 0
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
  let deep, local = channel cap Memory 17
  assert !send deep (lend m)
  await m
  try send deep m
  let own = try recv local
  assert memsize own == 4096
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
  let writer = try spawn cell quit rx
  try send tx (lend m)
  await m
  assert (try map u32 m)[0] == 41
  assert try await writer == 0
  let other, input = channel cap Memory
  let out, back = channel cap Memory
  let borrower = try spawn cell forward input out
  try send other (lend m)
  await m
  try send other (lend m)
  if let _ = recv back then panic "borrower forwarded Memory"
  await m
  assert (try map u32 m)[0] == 41
  assert try await borrower == 0
}

-- Refusal happens at the original send even with free slots. A second
-- attempt through select sees terminal refusal even with a full buffer.
fn buffered = {
  let offer, take = channel cap Memory 1
  let m = try memcreate 4096
  let tx, rx = channel cap Memory 1
  try send offer (lend m)
  assert !send tx (try recv take)
  await m
  try send tx (try memcreate 8192)
  try send offer (lend m)
  let grant = try recv take
  select {
    send tx grant ok => assert !ok
    default => panic "borrowed grant mistaken for backpressure"
  }
  await m
  let prior = try recv rx
  assert memsize prior == 8192
  try send tx (lend m)
  drop tx
  {
    let loan = try recv rx
    assert memsize loan == 4096
  }
  await m
  if let _ = recv rx then panic "refused grant queued"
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
fn full = {
  let tx, rx = channel cap Memory 1
  let m = try memcreate 16384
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
  let child = try spawn cell ordered rx held
  let a = try memcreate 4096
  let b = try memcreate 4096
  try send tx (lend a)
  try send tx (lend b)
  await b
  assert (try map u32 b)[0] == 2
  try send signal 1
  await a
  assert (try map u32 a)[0] == 1
  assert try await child == 0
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
  let child = try spawn cell duplicate rx
  try send tx (lend m)
  await m
  assert (try map u32 m)[0] == 7
  assert try await child == std.cell.FAULTED
}

fn send_second tx wchan int = { try send tx 2 }
fn release_reader_sender tx wchan rchan int = { drop tx }

-- The outer FIFO holds the only reader. The inner FIFO must keep
-- its buffered value ahead of the parked send while that reader moves.
fn nested_reader = {
  let tx, rx = channel int 1
  try send tx 1
  let pending = spawn coro send_second tx
  yield ()
  let outer, readers = channel rchan int 1
  try send outer rx
  let child = try spawn cell release_reader_sender outer
  let reader = try recv readers
  assert try recv reader == 1
  assert try recv reader == 2
  try await pending
  assert try await child == 0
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
  nested_reader ()
  full ()
  clone_denied ()
  print "lend: ok\n"
}
