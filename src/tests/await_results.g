-- tests.await_results: an await takes over the stacks of a coroutine's
-- result. Each case runs 100 times in one cell, so one stack lost a turn
-- runs out of the 64. Between a result's end and its use, others write over
-- every stack that is free, so one given back too early fails its check.
-- run: await_results: forms
-- run: await_results: timing
-- run: await_results: choices
-- run: await_results: tuples
-- run: await_results: sources
-- run: await_results: borrows
-- run: await_results: owners
-- run: await_results: discarded
-- run: await_results: canceled
-- run: await_results: races
-- run: await_results: crowded
-- run: await_results: ok

const TURNS int = 100

type Note = rec name str, marks slice int

global shared buffer int

fn main = {
  for i in 0..8 { push shared i }
  for i in 0..TURNS { forms i }
  print "await_results: forms\n"
  for i in 0..TURNS { timing i }
  print "await_results: timing\n"
  for i in 0..TURNS { choices i }
  print "await_results: choices\n"
  for i in 0..TURNS { tuples i }
  print "await_results: tuples\n"
  for i in 0..TURNS { sources i }
  print "await_results: sources\n"
  for i in 0..TURNS { borrows i }
  print "await_results: borrows\n"
  for i in 0..TURNS { owners i }
  print "await_results: owners\n"
  for i in 0..TURNS { discarded i }
  print "await_results: discarded\n"
  for i in 0..TURNS { canceled i }
  print "await_results: canceled\n"
  for i in 0..TURNS { ended i }
  for i in 0..TURNS { races i }
  print "await_results: races\n"
  for i in 0..TURNS { crowded i }
  print "await_results: crowded\n"
  print "await_results: ok\n"
}

fn fill n int -> buffer int = {
  var b = buffer int
  for i in 0..8 { push b (n + i) }
  b
}

fn holds xs slice int, n int -> bool = {
  if xs.len != 8 then return false
  for i in 0..8 { if xs[i] != n + i then return false }
  true
}

-- Write over the stacks that hold nothing.
fn scribble = {
  let a = fill 9001
  let b = fill 9002
  let c = fill 9003
  let d = fill 9004
  let e = Note { "scribble", copy a[0..8] }
  assert holds a[0..8] 9001 && holds b[0..8] 9002 && holds c[0..8] 9003 && holds d[0..8] 9004 && e.marks[0] == 9001
}

fn now n int -> buffer int = fill n

fn later n int, waits int -> buffer int = {
  let b = fill n
  for _ in 0..waits { yield () }
  b
}

fn row n int -> arr int = {
  let b = fill n
  copy b[0..8]
}

fn note n int -> Note = {
  let b = fill n
  yield ()
  Note { "a name too long to be kept inline", b[0..8] }
}

fn check xs buffer int, n int -> int = {
  scribble ()
  assert holds xs[0..xs.len] n
  xs.len
}

fn forward t task buffer int -> buffer int = try await t

fn once n int -> buffer int = {
  let t = spawn coro later n 1
  try await t
}

fn again n int -> buffer int = {
  let t = spawn coro once n
  let b = try await t
  scribble ()
  b
}

-- A let, an argument, a returned value, an assignment and a saved option.
fn forms n int = {
  let t = spawn coro now n
  var a = try await t
  let u = spawn coro row (n + 1)
  let b = try await u
  let v = spawn coro note (n + 2)
  let c = try await v
  let w = spawn coro now (n + 3)
  assert check (try await w) (n + 3) == 8
  let x = spawn coro now (n + 4)
  let d = forward x
  let y = spawn coro again (n + 5)
  let e = try await y
  let z = spawn coro later (n + 6) 1
  let saved = await z
  scribble ()
  push a 1
  assert a.len == 9 && holds a[0..8] n && holds b (n + 1) && holds c.marks[0..8] (n + 2) && c.name[0] == 97
  assert holds d[0..8] (n + 4) && holds e[0..8] (n + 5)
  if let f = saved then assert holds f[0..8] (n + 6) else panic "saved"
  let last = spawn coro later (n + 7) 2
  a = try await last
  scribble ()
  assert a.len == 8 && holds a[0..8] (n + 7) && holds d[0..8] (n + 4)
}

-- Awaited when done, long after, and before the end. A binding in a loop
-- takes a new stack each turn beside one that stays.
fn timing n int = {
  let early = spawn coro now n
  let slow = spawn coro later (n + 1) 5
  yield ()
  for _ in 0..3 {
    scribble ()
    yield ()
  }
  let b = try await slow
  let a = try await early
  assert holds a[0..8] n && holds b[0..8] (n + 1)
  for i in 0..5 {
    let t = spawn coro later (n + i) (i % 3)
    var c = try await t
    if i == 1 then continue
    c[0] = c[0] + 1
    let u = spawn coro now i
    let d = try await u
    scribble ()
    assert c[0] == n + i + 1 && holds d[0..8] i && holds a[0..8] n
    if i == 3 then break
  }
}

fn maybe n int -> opt buffer int = {
  yield ()
  if n % 2 == 0 then Some (fill n) else None
}

fn choices n int = {
  let t = spawn coro later n 1
  if let xs = await t then {
    scribble ()
    let u = spawn coro now (n + 1)
    if let ys = await u then assert holds xs[0..8] n && holds ys[0..8] (n + 1) else panic "second"
  } else panic "first"
  if let _ = await t then panic "a result twice"
  let v = spawn coro now (n + 2)
  match await v {
    Some xs => {
      scribble ()
      assert holds xs[0..8] (n + 2)
    }
    None => panic "match"
  }
  let w = spawn coro maybe n
  let r = try await w
  scribble ()
  if let xs = r then assert n % 2 == 0 && holds xs[0..8] n else assert n % 2 == 1
  let p = spawn coro note (n + 3)
  let kept = if let q = await p then holds q.marks[0..8] (n + 3) else false
  assert kept
}

fn pair n int -> buffer int, int, arr int = {
  let spare = fill 77
  yield ()
  assert holds spare[0..8] 77
  let b = fill (n + 1)
  fill n, 5, copy b[0..8]
}

fn relay n int -> buffer int, int, arr int = {
  let t = spawn coro pair n
  try await t
}

fn tuples n int = {
  let t = spawn coro pair n
  var a, five, b = try await t
  let u = spawn coro relay (n + 2)
  let whole = await u
  scribble ()
  let c, _, d = try whole
  push a 3
  assert five == 5 && a.len == 9 && holds a[0..8] n && holds b (n + 1)
  assert holds c[0..8] (n + 2) && holds d (n + 3)
  let i = spawn coro pair n
  let j = spawn coro pair (n + 10)
  let k = spawn coro row (n + 20)
  let l = spawn coro pair (n + 30)
  let two, ten, one, last = await i, j, k, l
  scribble ()
  let m, _, o = try two
  let p, _, q = try ten
  let r = try one
  let s, _, x = try last
  assert holds m[0..8] n && holds o (n + 1) && holds p[0..8] (n + 10) && holds q (n + 11)
  assert holds r (n + 20) && holds s[0..8] (n + 30) && holds x (n + 31)
  let v = spawn coro now (n + 4)
  let w = spawn coro later (n + 5) 2
  let e, f = await v, w
  scribble ()
  let g = try e
  let h = try f
  assert holds g[0..8] (n + 4) && holds h[0..8] (n + 5)
}

-- What the coroutine returns is not its own to give, or not whole.
fn given xs arr int -> arr int = xs

fn everyone -> buffer int = shared

fn middle n int -> arr int = {
  let q = note n
  copy q.marks
}

fn twice n int -> arr int, arr int = {
  let b = row n
  b, b
}

fn sources n int = {
  let mine = row n
  let t = spawn coro given mine
  var a = try await t
  a[0] = 0
  let u = spawn coro everyone
  var b = try await u
  b[0] = 1
  let v = spawn coro middle n
  let c = try await v
  let w = spawn coro twice n
  var d, e = try await w
  d[0] = 0
  scribble ()
  assert holds mine n && a[7] == n + 7 && shared[0] == 0 && b[0] == 1 && holds c n && d[0] == 0 && holds e n
}

global latest buffer int

-- The task ends while its awaiter's variable is read and written elsewhere.
fn replace xs ref buffer int, t task buffer int = {
  push xs 1
  xs = try await t
}

fn first xs buffer int, n int -> int = {
  let t = spawn coro later n 1
  let ys = try await t
  scribble ()
  xs[0] * 1000 + ys[0]
}

fn poke xs view int, n int = { xs[0] = n }

-- Writes its parameter through a view, then waits for a task that can take
-- the slot and the stacks of the one that made it.
fn spoil xs buffer int, n int -> int = {
  poke xs 9
  let t = spawn coro later n 1
  let ys = try await t
  scribble ()
  assert xs.len == 8 && xs[1] == n + 1 && xs[7] == n + 7
  xs[0] * 1000 + ys[0]
}

-- A replaced value is reached through every name it had, and a borrow of one
-- awaited value outlives the awaits after it.
fn borrows n int = {
  var a = fill n
  let t = spawn coro later (n + 1) 2
  replace a t
  scribble ()
  assert holds a[0..8] (n + 1)
  let u = spawn coro now (n + 2)
  latest = try await u
  let v = spawn coro now (n + 3)
  latest = try await v
  scribble ()
  assert holds latest[0..8] (n + 3)
  let x = spawn coro now n
  var kept = try await x
  let view = ref kept
  var last = copy kept[0..8]
  for i in 0..4 {
    let y = spawn coro later (n + i) (i % 2)
    let c = try await y
    assert view[7] == n + 7 && holds last[0..8] (if i == 0 then n else n + i - 1)
    last = copy c[0..8]
    let z = spawn coro now i
    if let d = await z then assert view[0] == n && c[7] == n + i + 7 && d[7] == i + 7
    assert first c 5 == (n + i) * 1000 + 5
  }
  assert spoil kept n == 9000 + n && holds view[0..8] n
  let s = spawn coro now n
  assert spoil (try await s) n == 9000 + n
}

fn line tx wchan int, n int -> wchan int, buffer int = {
  let b = fill n
  yield ()
  tx, b
}

-- The handle in a result has one owner, and goes with it.
fn owners n int = {
  let tx, rx = channel int 1
  let t = spawn coro line tx n
  let out, xs = try await t
  scribble ()
  assert holds xs[0..8] n
  try send out n
  assert try recv rx == n
  drop out
  if let _ = recv rx then panic "closed"
}

-- Holds five stacks for some turns.
fn keep n int -> bool = {
  let a = fill n
  let b = fill (n + 1)
  let c = fill (n + 2)
  let d = fill (n + 3)
  let e = fill (n + 4)
  for _ in 0..3 { yield () }
  holds a[0..8] n && holds b[0..8] (n + 1) && holds c[0..8] (n + 2) && holds d[0..8] (n + 3) && holds e[0..8] (n + 4)
}

-- Others hold 40 stacks, so the result lies on a high one.
fn crowded n int = {
  let a = spawn coro keep 0
  let b = spawn coro keep 10
  let c = spawn coro keep 20
  let d = spawn coro keep 30
  let e = spawn coro keep 40
  let f = spawn coro keep 50
  let g = spawn coro keep 60
  let h = spawn coro keep 70
  yield ()
  let t = spawn coro now n
  let xs = try await t
  scribble ()
  assert holds xs[0..8] n
  assert try await a && try await b && try await c && try await d
  assert try await e && try await f && try await g && try await h
}

fn discarded n int = {
  let a = spawn coro now n
  let b = spawn coro later n 2
  let _ = await b
  drop a
  let tx, rx = channel int 1
  let c = spawn coro line tx n
  yield ()
  yield ()
  drop c
  if let _ = recv rx then panic "a dropped result keeps its handle"
  let _ = spawn coro pair n
}

fn wait_for t task buffer int, out wchan int = {
  let own = fill 5
  let sum = if let xs = await t then xs[0] else -1
  scribble ()
  assert holds own[0..8] 5
  let _ = send out sum
}

-- The awaiter is canceled while the task still runs.
fn canceled n int = {
  let out, sums = channel int 1
  let t = spawn coro later n 6
  let w = spawn coro wait_for t (clone out)
  yield ()
  drop w
  yield ()
  yield ()
  scribble ()
  drop out
  let _ = recv sums
}

fn marked n int, done wchan int -> buffer int = {
  yield ()
  let b = fill n
  try send done n
  b
}

-- The awaiter is canceled between the task's end and its own next turn. It
-- still gets the result.
fn ended n int = {
  let done, seen = channel int 1
  let out, sums = channel int 1
  let t = spawn coro marked n done
  let w = spawn coro wait_for t out
  assert try recv seen == n
  drop w
  scribble ()
  assert try recv sums == n
}

-- Drop the awaiter on every turn around the task's end: before it, on the
-- turn when both are ready, and after it.
fn races n int = {
  let gate, go_on = channel int 8
  let out, sums = channel int 8
  for turn in 0..6 {
    let t = spawn coro later n 2
    let w = spawn coro wait_for t (clone out)
    for _ in 0..turn { yield () }
    drop w
    scribble ()
    try send gate turn
    assert try recv go_on == turn
  }
  for _ in 0..4 { yield () }
  scribble ()
  drop out
  for sum in sums { assert sum == n || sum == -1 }
}
