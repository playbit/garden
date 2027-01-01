-- tests.waits: what an exchange costs beside what has nothing to do with it
-- (docs/cells_plan.md, "Capacity inside one cell"). Two coroutines, and then
-- two cells, exchange values alone, beside idle Channels, beside suspended
-- tasks and after a peak of Channels that have closed. Each line says how
-- many of those there were and the cost of a round trip. tests/waits.py adds
-- how much memory the scheduler looks at in a turn.
-- run: waits: begin
-- run: waits: alone 0 local <n.n>
-- run: waits: begin
-- run: waits: alone 0 cells <n.n>
-- run: waits: begin
-- run: waits: idle 40 local <n.n>
-- run: waits: begin
-- run: waits: idle 40 cells <n.n>
-- run: waits: begin
-- run: waits: readers 40 local <n.n>
-- run: waits: begin
-- run: waits: readers 40 cells <n.n>
-- run: waits: begin
-- run: waits: crowd 40 local <n.n>
-- run: waits: begin
-- run: waits: crowd 40 cells <n.n>
-- run: waits: begin
-- run: waits: choices 40 local <n.n>
-- run: waits: begin
-- run: waits: choices 40 cells <n.n>
-- run: waits: begin
-- run: waits: idle 80 local <n.n>
-- run: waits: begin
-- run: waits: idle 80 cells <n.n>
-- run: waits: begin
-- run: waits: readers 80 local <n.n>
-- run: waits: begin
-- run: waits: readers 80 cells <n.n>
-- run: waits: begin
-- run: waits: crowd 80 local <n.n>
-- run: waits: begin
-- run: waits: crowd 80 cells <n.n>
-- run: waits: begin
-- run: waits: choices 80 local <n.n>
-- run: waits: begin
-- run: waits: choices 80 cells <n.n>
-- run: waits: begin
-- run: waits: remote 40 local <n.n>
-- run: waits: begin
-- run: waits: remote 40 cells <n.n>
-- run: waits: begin
-- run: waits: peak 80 local <n.n>
-- run: waits: begin
-- run: waits: peak 80 cells <n.n>
-- run: waits: begin
-- run: waits: alone 0 local <n.n>
-- run: waits: begin
-- run: waits: alone 0 cells <n.n>
-- run: waits: begin
-- run: waits: wide 16 local <n.n>
-- run: waits: begin
-- run: waits: sleepers 40 local <n.n>
-- run: waits: begin
-- run: waits: sleepers 40 cells <n.n>
-- run: waits: begin
-- run: waits: sleepers 80 local <n.n>
-- run: waits: begin
-- run: waits: sleepers 80 cells <n.n>
-- run: waits: ok

-- Main, pong and the two Channels of each exchange take the rest of what
-- one cell can have (lang/co.h). Each scene runs at this size and at twice it.
const FEW int = 40

const LOCAL int = 100000
const REMOTE int = 1000

-- The ends held for the other cell. A Channel is made for two cells if any
-- path could take its end to one, so nothing here may share code or a type
-- with the exchanges and Channels within the cell.
type Peer = rec tx wchan int, rx rchan int

type Pair = rec tx wchan int, rx rchan int

-- A canceled reader needs a turn to finish, hence the yields. Nothing ends a
-- sleep before its time, so the sleepers come last and only add up. Their
-- deadlines are an hour away, in no order.
fn main = {
  let out, input = channel int
  let back, answers = channel int
  let held, gifts = channel wchan int
  let _ = try spawn cell other input back gifts
  var peer = Peer { out, answers }
  assert trip (ref peer) 1 == 1
  measure "alone" 0 (ref peer)
  for turn in 1..3 {
    let n = turn * FEW
    idle n (ref peer)
    readers n (ref peer)
    yield ()
    crowd n (ref peer)
    yield ()
    choices n (ref peer)
    yield ()
  }
  remote FEW (ref peer) (clone held)
  yield ()
  peak (2 * FEW) (ref peer)
  measure "alone" 0 (ref peer)
  wide ()
  var asleep = buffer task int
  let hour = monotime () + 3600sec
  for turn in 1..3 {
    for i in 0..FEW { push asleep (spawn coro sleep (hour + i * 37 % FEW * 1ms)) }
    yield ()
    measure "sleepers" (turn * FEW) (ref peer)
  }
  print "waits: ok\n"
  exit 0
}

-- One exchange within the cell and one with the other cell.
fn measure name str, n int, peer ref Peer = {
  let atx, arx = channel int
  let btx, brx = channel int
  let task = spawn coro pong arx btx
  for turn in 0..2 {
    let rounds = if turn == 0 then LOCAL / 10 else LOCAL
    if turn == 1 then print "waits: begin\n"
    let t0 = cpuTicks ()
    var sum = 0
    for i in 0..rounds {
      try send atx i
      sum = sum + try recv brx
    }
    if turn == 1 then report name n "local" LOCAL (cpuTicks () - t0)
    assert sum == rounds * (rounds + 1) / 2
  }
  drop atx
  try await task
  assert trip (ref peer) (REMOTE / 10) > 0
  print "waits: begin\n"
  let t0 = cpuTicks ()
  let sum = trip (ref peer) REMOTE
  report name n "cells" REMOTE (cpuTicks () - t0)
  assert sum == REMOTE * (REMOTE + 1) / 2
}

fn report name str, n int, kind str, rounds int, ticks int = {
  let t = ticks * 1000000000 / cpuHz ()
  print "waits: " name " " n " " kind " " (t / rounds) "." (t % rounds * 10 / rounds) "\n"
}

fn trip peer ref Peer, rounds int -> int = {
  var sum = 0
  for i in 0..rounds {
    try send peer.tx i
    sum = sum + try recv peer.rx
  }
  sum
}

fn pong a rchan int, b wchan int = { for v in a { try send b (v + 1) } }

-- The other cell answers, and keeps the writers it is given.
fn other a rchan int, b wchan int, gifts rchan wchan int = {
  let _ = spawn coro keep gifts
  for v in a { try send b (v + 1) }
}

fn keep gifts rchan wchan int = {
  var all = buffer wchan int
  for tx in gifts { push all tx }
}

-- Channels that nobody waits for.
fn idle n int, peer ref Peer = {
  var all = buffer Pair
  for _ in 0..n {
    let tx, rx = channel int
    push all Pair { tx, rx }
  }
  measure "idle" n (ref peer)
}

-- A task parked on each of n Channels.
fn readers n int, peer ref Peer = {
  var writers = buffer wchan int
  var tasks = buffer task int
  for _ in 0..n {
    let tx, rx = channel int
    push writers tx
    push tasks (spawn coro count rx)
  }
  yield ()
  measure "readers" n (ref peer)
  for i in 0..n { try send writers[i] i }
}

fn count rx rchan int -> int = {
  var n = 0
  for _ in rx { n = n + 1 }
  n
}

-- All the tasks on one Channel.
fn crowd n int, peer ref Peer = {
  let tx, rx = channel int
  var tasks = buffer task int
  for _ in 0..n { push tasks (spawn coro count (clone rx)) }
  yield ()
  measure "crowd" n (ref peer)
  for i in 0..n { try send tx i }
}

fn sleep deadline MonoTime -> int = select { until deadline => 0 }

-- Tasks that wait for either of two Channels or a deadline.
fn choices n int, peer ref Peer = {
  let tx, rx = channel int
  let stop, stopped = channel int
  var tasks = buffer task int
  let hour = monotime () + 3600sec
  for i in 0..n { push tasks (spawn coro choose (clone rx) (clone stopped) (hour + i * 1ms)) }
  yield ()
  measure "choices" n (ref peer)
  for i in 0..n { if i % 2 == 0 then try send tx i else try send stop i }
}

fn choose rx rchan int, stop rchan int, deadline MonoTime -> int = select {
  recv rx _ => 1
  recv stop _ => 2
  until deadline => 3
}

-- Tasks parked on Channels whose writers are in the other cell.
fn remote n int, peer ref Peer, held wchan wchan int = {
  var tasks = buffer task int
  for _ in 0..n {
    let tx, rx = channel int
    push tasks (spawn coro count rx)
    try send held tx
  }
  yield ()
  measure "remote" n (ref peer)
}

-- After n Channels were open at once and have closed.
fn peak n int, peer ref Peer = {
  {
    var all = buffer Pair
    for _ in 0..n {
      let tx, rx = channel int
      push all Pair { tx, rx }
    }
    assert all.len == n
  }
  measure "peak" n (ref peer)
}

-- A choice of sixteen of which the last is ready.
fn wide = {
  let quiet, none = channel int
  let atx, arx = channel int
  let btx, brx = channel int
  let task = spawn coro pick none arx btx
  print "waits: begin\n"
  let t0 = cpuTicks ()
  for i in 0..LOCAL {
    try send atx i
    assert try recv brx == i + 1
  }
  report "wide" 16 "local" LOCAL (cpuTicks () - t0)
  drop atx
  try await task
  drop quiet
}

fn pick q rchan int, a rchan int, b wchan int = {
  loop {
    let v = select {
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv q v => v
      recv a v => v
    }
    if let x = v then try send b (x + 1) else break
  }
}
