-- An earlier pending send requests no reply. The second request must
-- pull for itself. The peer needs that pull to send 20 before it can
-- accept the first request and answer it with 10.
-- run: ride_two: ok

fn main = {
  let xtx, xrx = channel int
  let ytx, yrx = channel int 1
  let rtx, rrx = channel int
  let stx, srx = channel int
  let _ = try spawn cell peer xrx yrx rtx stx
  let b = spawn coro second srx ytx (clone rrx)
  let a = spawn coro asker xtx (clone rrx)
  let p = try await a
  let q = try await b
  assert p == 10 && q == 20
  print "ride_two: ok\n"
}

fn asker x wchan int, r rchan int -> int = {
  try send x 1
  try recv r
}

fn second s rchan int, y wchan int, r rchan int -> int = {
  assert try recv s == 0
  try send y 2
  try recv r
}

fn peer x rchan int, y rchan int, r wchan int, s wchan int = {
  let freq = cpuHz ()
  let t0 = cpuTicks ()
  while cpuTicks () - t0 < freq / 50 { }
  try send s 0
  assert try recv y == 2
  try send r 20
  assert try recv x == 1
  try send r 10
}
