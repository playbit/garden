-- run: many_tasks: alone: <n.nn> ns
-- run: many_tasks: beside 1,000 waiting tasks: <n.nn> ns
-- run: many_tasks: after the tasks: <n.nn> ns
-- run: many_tasks: beside 1,000 idle channels: <n.nn> ns
-- run: many_tasks: beside 10,000 idle channels: <n.nn> ns
-- run: many_tasks: after the channels: <n.nn> ns
-- run: many_tasks: dropped 1000 channels, each queued in the next
-- run: many_tasks: 1000 tasks and 10000 channels at once: ok
-- Native G has no limit on either (docs/lang.md, "Channels"). Each round trip
-- between two coroutines should cost the same beside the others and after
-- they are gone.

const TASKS int = 1000
const PEAK int = 10000

-- The cell's 64 KiB for buffers hold somewhat more of these.
const DEEP int = 1000

-- A task cannot leave the cell, so these Channels are all in it.
type Link = rec next opt rchan Link, held opt task int

fn pong a rchan int, b wchan int = { for v in a { try send b (v + 1) } }

fn hold gate rchan int, n int -> int = {
  let _ = recv gate
  n
}

-- The mean time of a round trip in hundredths of a nanosecond.
fn exchange -> int = {
  let atx, arx = channel int
  let btx, brx = channel int
  let p = spawn coro pong arx btx
  let n = 100000
  let start = cpuTicks ()
  for i in 0..n {
    try send atx i
    assert try recv brx == i + 1
  }
  let ticks = cpuTicks () - start
  drop atx
  try await p
  ticks * 1000 / (cpuHz () / 1000000) * 100 / n
}

fn report what str, hundredths int = {
  print "many_tasks: " what ": " (hundredths / 100) "." (hundredths % 100 / 10) (hundredths % 10) " ns\n"
}

fn waiting = {
  let gate, rx = channel int
  var held = buffer task int
  for i in 0..TASKS { push held (spawn coro hold (clone rx) i) }
  yield ()
  report "beside 1,000 waiting tasks" (exchange ())
  drop rx
  drop gate
  var sum = 0
  for i in 0..TASKS { sum = sum + try await held[i] }
  assert sum == TASKS * (TASKS - 1) / 2
}

fn idle n int = {
  var tx = buffer wchan int
  var rx = buffer rchan int
  for _ in 0..n {
    let a, b = channel int
    push tx a
    push rx b
  }
  report (if n == PEAK then "beside 10,000 idle channels" else "beside 1,000 idle channels") (exchange ())
}

-- Each reader's only holder is a message in the next, and the last reader goes
-- at the end of this function.
fn nested = {
  let tx, rx = channel Link 1
  try send tx Link { }
  for _ in 0..DEEP {
    let outer, next = channel Link 1
    try send outer (try recv rx)
    try send tx Link { next = Some next }
  }
}

fn main = {
  report "alone" (exchange ())
  waiting ()
  report "after the tasks" (exchange ())
  idle 1000
  idle PEAK
  report "after the channels" (exchange ())
  nested ()
  print "many_tasks: dropped " DEEP " channels, each queued in the next\n"
  print "many_tasks: " TASKS " tasks and " PEAK " channels at once: ok\n"
  exit 0
}
