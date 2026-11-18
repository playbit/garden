-- fmt: same
-- Concurrency (lang.md 4): go, await, spawn, channels and their handles, select.
fn tasks -> arr byte = {
  let a = go fetch "info_a"
  let b = go fetch "info_b"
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
  let w = try spawn worker (clone work) (clone done)
  let w2 = try spawn worker work done
  try send jobs 3
  let r = try recv results
  assert r == 30
  drop jobs
}
fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10) } }
fn selects a rchan int, b wchan int, x int -> int = {
  select {
    recv a v => v
    send b x => 0
    default => 1
  }
  select { }
  select {
    recv a v => {
      f v
      g v
    }
  }
  0
}
