-- tests.live_lifetimes: each case gives back every data stack it claims.
-- A case runs 100 times in one cell, so one stack lost a turn runs out of
-- the 64. held_stacks checks that no value is written over.
-- run: live_lifetimes: exits
-- run: live_lifetimes: results
-- run: live_lifetimes: scattered
-- run: live_lifetimes: tasks
-- run: live_lifetimes: canceled
-- run: live_lifetimes: select
-- run: live_lifetimes: cells
-- run: live_lifetimes: ok

const TURNS int = 100

type Note = rec name str, marks slice int

fn main = {
  for i in 0..TURNS { exits i }
  print "live_lifetimes: exits\n"
  for i in 0..TURNS { results i }
  print "live_lifetimes: results\n"
  for i in 0..TURNS { scattered i }
  print "live_lifetimes: scattered\n"
  for i in 0..TURNS { tasks i }
  print "live_lifetimes: tasks\n"
  for i in 0..TURNS { canceled i }
  print "live_lifetimes: canceled\n"
  for i in 0..TURNS { selects i }
  print "live_lifetimes: select\n"
  for i in 0..3 { cells i }
  print "live_lifetimes: cells\n"
  print "live_lifetimes: ok\n"
}

fn fill n int -> buffer int = {
  var b = buffer int
  for i in 0..8 { push b (n + i) }
  b
}

fn total xs view int -> int = {
  var sum = 0
  for x in xs { sum = sum + x }
  sum
}

fn marked n Note -> int = {
  var sum = 0
  for x in n.marks { sum = sum + x }
  sum
}

fn sum_of n int -> int = 8 * n + 28

-- Leave by return, break and continue with values live at each depth.
fn early n int -> int = {
  let a = fill n
  for i in 0..10 {
    let b = fill i
    if i == 2 then continue
    while total (fill i) < sum_of 5 {
      let c = fill (i + 1)
      if total c[0..c.len] == sum_of 4 then return total a[0..a.len] + total b[0..b.len]
      break
    }
    if i == 9 then break
  }
  0
}

fn exits n int = { assert early n == sum_of n + sum_of 3 }

fn pair n int -> buffer int, buffer int = {
  let spare = fill 1000
  assert spare.len == 8
  fill n, fill (n + 1)
}

fn note n int -> Note = {
  let b = fill n
  Note { "note", b[0..8] }
}

fn nested n int -> buffer int, Note = {
  let a, b = pair n
  assert total a[0..a.len] == sum_of n
  b, note n
}

fn results n int = {
  let a, b = pair n
  let c, d = nested n
  let e = if n % 2 == 0 then fill n else fill (n + 1)
  assert total a[0..a.len] == sum_of n && total b[0..b.len] == sum_of (n + 1)
  assert total c[0..c.len] == sum_of (n + 1) && marked d == sum_of n
  assert total e[0..e.len] == sum_of (n + n % 2)
}

fn hold gate rchan int, n int -> int = {
  let b = fill n
  let _ = recv gate
  total b[0..b.len]
}

-- Every other task ends, so the stacks that are free lie apart. Values
-- made then need no run of neighbors.
fn scattered n int = {
  let short, a = channel int
  let long, b = channel int
  var odd = buffer task int
  var even = buffer task int
  for i in 0..20 {
    push even (spawn coro hold (clone a) i)
    push odd (spawn coro hold (clone b) i)
  }
  yield ()
  drop short
  var sum = 0
  for i in 0..20 { sum = sum + i }
  let c, d = nested n
  let e = fill n
  yield ()
  assert total c[0..c.len] == sum_of (n + 1) && marked d == sum_of n && total e[0..e.len] == sum_of n
  drop long
  drop even
  drop odd
}

fn later n int -> Note = {
  let a = fill n
  yield ()
  let b = note n
  assert total a[0..a.len] == marked b
  b
}

-- A result stays through other work until it is awaited. One that nobody
-- awaits goes with its task.
fn tasks n int = {
  let a = spawn coro later n
  let b = spawn coro later (n + 1)
  let lost = spawn coro later (n + 2)
  for _ in 0..4 { yield () }
  results n
  let y = try await b
  let x = try await a
  assert marked x == sum_of n && marked y == sum_of (n + 1)
  drop lost
}

fn take rx rchan buffer int = {
  let own = fill 1
  let got = recv rx
  assert own.len == 8
  if let _ = got then panic "canceled receive took a value"
}

fn put tx wchan buffer int, n int = {
  let own = fill n
  let _ = send tx (fill (n + 1))
  assert total own[0..own.len] == sum_of n
}

-- Tasks dropped while they wait to receive and to send.
fn canceled n int = {
  let tx, rx = channel buffer int
  let a = spawn coro take (clone rx)
  yield ()
  drop a
  yield ()
  let b = spawn coro put (clone tx) n
  yield ()
  drop b
  yield ()
}

-- The losing case built its message before the select chose another.
fn selects n int = {
  let tx, rx = channel buffer int
  let go_on, gate = channel int 1
  try send go_on n
  select {
    send tx (fill n) _ => panic "nobody receives"
    recv gate v => assert try v == n
  }
  let t = spawn coro put (clone tx) n
  select {
    recv rx xs => {
      let got = try xs
      assert total got[0..got.len] == sum_of (n + 1)
    }
  }
  try await t
}

fn child n int, done wchan int = {
  for i in 0..TURNS {
    exits i
    results i
  }
  try send done n
}

fn cells n int = {
  let done, finished = channel int
  let _ = try spawn cell child n done
  assert try recv finished == n
}
