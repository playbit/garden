-- run: slot_reuse: ok
-- Tasks and channels come and go around ones that stay. Every survivor
-- keeps its values, a canceled task leaves nothing behind for the next
-- user of its place, and ties between deadlines go by that place: a new
-- task takes the lowest free one.

type Held = rec tx wchan int, rx rchan int

fn echo rx rchan int, tx wchan int = { for v in rx { try send tx (v * 3) } }

fn hold gate rchan int, n int -> int = {
  let _ = recv gate
  n
}

-- The channels that stay hold a value each while 5,000 others pass.
fn channels = {
  var held = buffer 24 Held
  for i in 0..24 {
    let tx, rx = channel int 2
    try send tx i
    push held Held { tx = tx, rx = rx }
  }
  for round in 0..1000 {
    let atx, arx = channel int
    let btx, brx = channel int 5
    let t = spawn coro echo arx btx
    try send atx round
    assert try recv brx == round * 3
    let ctx, crx = channel int 40
    try send ctx round
    drop crx
    assert !send ctx 1
    drop atx
    try await t
  }
  for i in 0..held.len {
    try send held[i].tx (i + 100)
    assert try recv held[i].rx == i
    assert try recv held[i].rx == i + 100
  }
}

-- Cancel tasks in the middle and start others in their places.
fn tasks = {
  let gate, rx = channel int
  let first = spawn coro hold (clone rx) 1
  for i in 0..2000 {
    let a = spawn coro hold (clone rx) i
    let b = spawn coro hold (clone rx) (i + 1)
    yield ()
    drop a
    let c = spawn coro hold (clone rx) (i + 2)
    yield ()
    drop b
    drop c
  }
  drop rx
  drop gate
  assert try await first == 1
}

fn nap due MonoTime, n int, out wchan int = {
  select { until due => { } }
  try send out n
}

fn order rx rchan int, a int, b int, c int = {
  assert try recv rx == a
  assert try recv rx == b
  assert try recv rx == c
}

-- The first three end in the order 3, 1, 2. The next three take places
-- 1, 2 and 3 all the same, and wake in that order.
fn ties = {
  let out, rx = channel int 8
  for _ in 0..3 {
    let now = monotime ()
    let a = spawn coro nap (now + 2ms) 1 (clone out)
    let b = spawn coro nap (now + 3ms) 2 (clone out)
    let c = spawn coro nap (now + 1ms) 3 (clone out)
    order (clone rx) 3 1 2
    try await c
    try await a
    try await b
    let due = monotime () + 1ms
    let d = spawn coro nap due 1 (clone out)
    let e = spawn coro nap due 2 (clone out)
    let f = spawn coro nap due 3 (clone out)
    order (clone rx) 1 2 3
    try await d
    try await e
    try await f
  }
}

fn main = {
  channels ()
  tasks ()
  ties ()
  print "slot_reuse: ok\n"
  exit 0
}
