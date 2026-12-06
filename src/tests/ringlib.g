-- tests.ringlib: std.ring between two cells. main sends Jobs to a worker
-- cell through one ring and takes Results from another: a burst of twice
-- what a ring holds before it takes any result, so that a side waits on a
-- full ring, then timed round trips, one value each way. A last Job asks
-- the worker for its count of jobs, and the worker returns. Its end ends
-- main's take, and main's puts then fill the ring and fail. The spawn
-- carries the two parts and no more: they are the eight handles a message
-- holds. Exit 0.
-- run: ringlib: 32 results, sum 1024
-- run: ringlib: 100000 round trips, <n> ns each
-- run: ringlib: worker took 100032 jobs
-- run: ringlib: 16 jobs put after the worker left
-- run: ringlib: ok

type Job = rec id int, x int, y int
type Result = rec id int, sum int

const BURST int = 32
const ROUNDS int = 100000

-- The id of the Job that asks for the worker's count, and of its Result.
const LAST int = -1

fn main = {
  use std.ring
  let jobtx, jobrx = ring.make ()
  let restx, resrx = ring.make ()
  let _ = try spawn cell worker jobrx restx
  var jobs = try ring.sender jobtx
  var results = try ring.receiver resrx
  for i in 0..BURST { assert ring.put jobs Job { id = i, x = i, y = i + 1 } }
  var sum = 0
  var r = Result { }
  for i in 0..BURST {
    assert ring.take results r
    assert r.id == i
    sum = sum + r.sum
  }
  print "ringlib: " BURST " results, sum " sum "\n"
  let freq = cpuHz ()
  let t0 = cpuTicks ()
  for i in 0..ROUNDS {
    assert ring.put jobs Job { id = i, x = i, y = 1 }
    assert ring.take results r
    assert r.sum == i + 1
  }
  let t = ns (cpuTicks () - t0) freq
  print "ringlib: " ROUNDS " round trips, " (t / ROUNDS) " ns each\n"
  assert ring.put jobs Job { id = LAST }
  assert ring.take results r
  assert r.id == LAST
  print "ringlib: worker took " r.sum " jobs\n"
  assert !ring.take results r
  var lost = 0
  while ring.put jobs (Job { }) { lost = lost + 1 }
  print "ringlib: " lost " jobs put after the worker left\n"
  assert lost == ring.SLOTS
  print "ringlib: ok\n"
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

fn worker jobrx std.ring.Rx, restx std.ring.Tx = {
  use std.ring
  var jobs = try ring.receiver jobrx
  var results = try ring.sender restx
  var n = 0
  var j = Job { }
  while ring.take jobs j && j.id != LAST {
    assert ring.put results Result { id = j.id, sum = j.x + j.y }
    n = n + 1
  }
  assert ring.put results Result { id = LAST, sum = n }
}
