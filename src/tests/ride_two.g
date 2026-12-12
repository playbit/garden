-- tests.ride_two: a second send that would ride on the same rchan while
-- an earlier ride's send is pending must not sleep without its receive's
-- request (lang/crtbedrock/send.c g_bedrock_then, then_seq; docs/lang.md 4, "A
-- send and the receive after it"). asker sends 1 on x, which peer takes
-- only at the end, and receives from r next: it rides, its request left
-- for when the send completes. second, woken by peer's 0 on s, sends 2 on
-- y (one-value buffer: done at once) and receives from r next. If it rode
-- too, asking for nothing since asker's request stands, the cell would
-- sleep with no request out: peer's 20 on r would wait for one, so peer
-- would never take x, and asker's request never come. It does not ride:
-- it parks and asks for 20 itself, then peer takes x and sends asker 10.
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
