-- tests.ping_pong: the A6 measurement (docs/lang_plan.md A6 and A6b,
-- docs/measurements/lang-a6-coroutines.md, lang-a6b-handles.md): two
-- coroutines exchange 1,000,000 values over two unbuffered channels, a
-- round trip each, timed
-- with the counter. Every send parks until its receiver takes the value,
-- so a round trip is two handoffs and two returns to the scheduler. The
-- sum of what came back checks that every value made the trip once. The
-- drop of the first channel's wchan ends the other coroutine's loop. Exit 0.
-- run: ping_pong: 1000000 round trips: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: ping_pong: ok

fn main = {
  let atx, arx = channel int
  let btx, brx = channel int
  let p = spawn coro pong arx btx
  let freq = cpuHz ()
  if freq == 0 then panic "ping_pong: CNTFRQ_EL0 is zero\n"
  let n = 1000000
  var sum = 0
  let t0 = cpuTicks ()
  for i in 0..n {
    try send atx i
    sum = sum + try recv brx
  }
  let t1 = cpuTicks ()
  let t = ns (t1 - t0) freq
  print "ping_pong: " n " round trips: " (t1 - t0) " ticks, " t " ns, " (t / n) "." (t % n * 100 / n / 10) (t % n * 100 / n % 10) " ns each\n"
  drop atx
  try await p
  assert sum == n * (n + 1) / 2
  print "ping_pong: ok\n"
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq
fn pong a rchan int, b wchan int = { for v in a { try send b (v + 1) } }
