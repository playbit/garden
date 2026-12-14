-- fmt: same
-- Concurrency (lang.md 4): spawn coro, await, spawn cell, channels and their handles, select.
fn tasks -> arr byte = {
  let a = spawn coro fetch "info_a"
  let b = spawn coro fetch "info_b"
  let x, y = await a, b
  write x
  write y
  x
}
fn fetch name view byte -> arr byte = {
  let src = open name
  try recv src
}
fn actors = {
  let jobs, work = channel int
  let done, results = channel int 16
  let w = try spawn cell worker (clone work) (clone done)
  let w2 = try spawn cell worker work done
  try send jobs 3
  let r = try recv results
  assert r == 30
  drop jobs
}
fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10) } }
fn selects a rchan int, b wchan int, x int -> int = {
  select {
    recv a v => try v
    send b x _ => 0
    default => 1
  }
  select {
    recv a v => try v
    until (monotime () + 5ms) => 2
  }
  select { }
  select {
    recv a message => {
      let v = try message
      f v
      g v
    }
  }
  0
}
