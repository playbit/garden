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
      recv stop n => n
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

fn forward rx rchan cap Memory, out wchan cap Memory = {
  let m = try recv rx
  assert !send out (lend m)
  await m
  assert memsize m == 4096
  assert !send out m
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

fn drain rx rchan cap Memory = {
  let m = try recv rx
  assert memsize m == 4096
}

-- The outer channel already has room. Only draining the inner queue
-- can make the writer transferable and wake this select.
fn retry_writer = {
  let offer, take = channel cap Memory 1
  let m = try memcreate 4096
  try send offer (lend m)
  let tx, rx = channel cap Memory 1
  try send tx (try recv take)
  let outer, back = channel wchan cap Memory 1
  let _ = try spawn cell release_writer (clone outer)
  let t = spawn coro drain (clone rx)
  select { send outer (clone tx) => { } }
  try await t
  await m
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

-- A canceled pending send returns false even though its loan is in
-- Bedrock. A canceled await must still wait for the actual return.
fn pending tx wchan cap Memory, done wchan int = {
  let m = try memcreate 4096
  assert !send tx (lend m)
  await m
  try send done (int (try map u32 m)[0])
}

fn cancel = {
  let tx, rx = channel cap Memory
  let done, result = channel int 1
  let t = spawn coro pending tx done
  yield ()
  drop t
  yield ()
  {
    let m = try recv rx
    (try map u32 m)[0] = 42
  }
  assert try recv result == 42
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
  full false
  full true
  retry_writer ()
  clone_denied ()
  print "lend: ok\n"
}
