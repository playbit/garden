-- tests.live_lifetimes: each case gives back every data stack it claims.
-- A case runs 100 times in one cell, so one stack lost a turn runs out of
-- the 64. held_stacks checks that no value is written over.
-- run: live_lifetimes: exits
-- run: live_lifetimes: results
-- run: live_lifetimes: assigned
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
  assigned ()
  print "live_lifetimes: assigned\n"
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

fn nested n int -> buffer int, buffer int = {
  let a, b = pair n
  assert total a[0..a.len] == sum_of n
  b, fill n
}

fn results n int = {
  let a, b = pair n
  let c, d = nested n
  let e = if n % 2 == 0 then fill n else fill (n + 1)
  assert total a[0..a.len] == sum_of n && total b[0..b.len] == sum_of (n + 1)
  assert total c[0..c.len] == sum_of (n + 1) && total d[0..d.len] == sum_of n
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
  assert total c[0..c.len] == sum_of (n + 1) && total d[0..d.len] == sum_of n && total e[0..e.len] == sum_of n
  drop long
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
  let got = try recv rx
  assert total got[0..got.len] == sum_of (n + 1)
  try await t
}

global kept buffer Note

fn store dst ref buffer Note, src buffer Note = { dst = src }

fn large n int -> buffer Note = {
  var marks = buffer int
  for i in 0..131072 { push marks (n + i) }
  var notes = buffer Note
  for _ in 0..11 { push notes Note { "large", marks } }
  notes
}

-- An assignment leaves the space of the old value's slices to the new
-- value's. 100 assignments of 11 MiB are more than its half of a stack.
fn assigned = {
  let a = large 0
  let b = large 5
  var own = buffer Note
  for i in 0..TURNS {
    let n = i % 2 * 5
    if n == 0 then {
      kept = a
      store (ref own) b
    } else {
      kept = b
      store (ref own) a
    }
    for j in 0..11 {
      assert kept.len == 11 && kept[j].marks.len == 131072 && kept[j].marks[131071] == 131071 + n
      assert own[j].marks[0] == 5 - n && own[j].name.len == 5
    }
  }
  kept = buffer Note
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
  let running = try spawn cell child n done
  assert try recv finished == n
  assert try await running == 0
}
