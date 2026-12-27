-- A select offers a growable buffer: what a call made, a binding, one that a
-- later case changes, and one for a port that may be absent. The receiver
-- gets the value as it was when its case was evaluated.
--
-- run: select_buffer: ok

fn fill n int -> buffer int = {
  var b = buffer int
  for i in 0..4 { push b (n + i) }
  b
}

fn call tx wchan buffer int, stop rchan int = {
  select {
    send tx (fill 10) ok => assert ok
    recv stop _ => panic "stopped"
  }
}

fn named tx wchan buffer int, stop rchan int = {
  var b = fill 20
  select {
    send tx b ok => assert ok
    recv stop _ => panic "stopped"
  }
  assert b[3] == 23
}

fn later b ref buffer int -> MonoTime = {
  b[0] = 99
  monotime () + 10sec
}

fn changed tx wchan buffer int = {
  var b = fill 30
  select {
    send tx b ok => assert ok
    until (later (ref b)) => panic "stopped"
  }
  assert b[0] == 99
}

fn one tx opt wchan buffer int, end MonoTime, n int -> bool = {
  select {
    send tx (fill n) ok => ok
    until end => false
  }
}

fn expect x view int, n int = { assert x.len == 4 && x[0] == n && x[3] == n + 3 }

fn main = {
  let tx, rx = channel buffer int
  let halt, stop = channel int
  let a = spawn coro call (clone tx) (clone stop)
  let r10 = try recv rx
  expect r10[0..r10.len] 10
  let b = spawn coro named (clone tx) (clone stop)
  let r20 = try recv rx
  expect r20[0..r20.len] 20
  let c = spawn coro changed (clone tx)
  yield ()
  let r30 = try recv rx
  expect r30[0..r30.len] 30
  try await a
  try await b
  try await c
  let d = spawn coro one (Some (clone tx)) (monotime () + 10sec) 40
  let r40 = try recv rx
  expect r40[0..r40.len] 40
  assert try await d
  assert !one None (monotime ()) 50
  drop halt
  print "select_buffer: ok\n"
}
