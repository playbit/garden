-- expect: ok
-- run: until: reached
-- run: until: slept
-- run: until: timeout
-- run: until: recv 7
-- run: until: woke 1
-- run: until: woke 2
-- run: until: woke 3
-- run: until: value 1
-- run: until: default
-- run: until: never
-- run: until: sleep
-- run: until: busy
-- run: until: ok
-- select's until case (lang.md 4): a deadline already reached is ready where
-- it stands, before a recv that is; one ahead parks the coroutine, alone or
-- beside a recv, and the cell is not asleep meanwhile; a value sent before
-- the deadline takes the recv case; three sleepers wake in the order of
-- their deadlines, not of their starts; select until as a value; with
-- default nothing waits; the largest reading is a deadline never ready;
-- sleep, the prelude's, is such a select; and a sleeper is woken at a
-- yield of a coroutine that never waits.
fn feeder tx wchan int, d Duration = {
  select { until (monotime () + d) => { } }
  try send tx 7
}
fn sleeper tx wchan int, d Duration, id int = {
  select { until (monotime () + d) => try send tx id }
}
fn main = {
  let tx, rx = channel int 4
  try send tx 5
  select { until (monotime ()) => print "until: reached\n"; recv rx _ => panic "until: a value before a deadline reached\n" }
  let _ = try recv rx
  let t0 = monotime ()
  select { until (t0 + 5ms) => print "until: slept\n" }
  assert monotime () - t0 >= 5ms
  let t1 = monotime ()
  select { recv rx _ => panic "until: a value from nowhere\n"; until (t1 + 5ms) => print "until: timeout\n" }
  assert monotime () - t1 >= 5ms
  let f = spawn coro feeder (clone tx) 2ms
  select { recv rx v => print "until: recv " v "\n"; until (monotime () + 1sec) => panic "until: the deadline before the value\n" }
  try await f
  let a = spawn coro sleeper (clone tx) 30ms 3
  let b = spawn coro sleeper (clone tx) 10ms 1
  let c = spawn coro sleeper (clone tx) 20ms 2
  for _ in 0..3 { let id = try recv rx; print "until: woke " id "\n" }
  try await a
  try await b
  try await c
  let picked = select { recv rx v => v; until (monotime () + 1ms) => 1 }
  print "until: value " picked "\n"
  select { until (monotime () + 1sec) => panic "until: a deadline ahead was ready\n"; default => print "until: default\n" }
  select { until 0x7fffffffffffffff => panic "until: never came\n"; default => print "until: never\n" }
  let t2 = monotime ()
  sleep 2ms
  assert monotime () - t2 >= 2ms
  print "until: sleep\n"
  let s = spawn coro sleeper (clone tx) 2ms 1
  var woke = 0
  while woke == 0 {
    yield ()
    select { recv rx v => woke = v; default => { } }
  }
  try await s
  print "until: busy\n"
  print "until: ok\n"
  exit 0
}
