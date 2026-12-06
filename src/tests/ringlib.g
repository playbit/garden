-- tests.ringlib: std.ring between two cells. main puts Jobs for a worker
-- cell and takes its Results through one pair of rings: a burst of twice
-- what a ring holds before it takes any result, so that an end waits on a
-- full ring, then timed round trips, one value each way, then slow ones:
-- each cell is busy for longer than the other looks before it sends, so
-- the other sleeps in its take and a wake ends its nap. Then main puts
-- more jobs than a ring holds past a job that keeps the worker busy, and
-- sleeps in its put. main counts the naps in the two pages: 50 on each
-- side and one or two in the put where each cell has a CPU, fewer where
-- they share one, and one more for a wake left over. Half of 50 between
-- the two sides is the least it accepts. A last Job asks the
-- worker for its count of jobs, and the worker returns. Its end ends
-- main's take, and main's puts then fill the ring and fail. A second cell
-- writes counts no end can have made into its page and returns: main's
-- end reads a closed ring and main lives. Exit 0.
-- run: ringlib: 32 results, sum 1024
-- run: ringlib: 100000 round trips, <n> ns each
-- run: ringlib: 50 slow round trips, <n> naps here and <n> there
-- run: ringlib: 17 jobs put past a busy worker, <n> naps
-- run: ringlib: worker took 100100 jobs
-- run: ringlib: 16 jobs put after the worker left
-- run: ringlib: counts out of range read as closed
-- run: ringlib: ok

type Job = rec id int, x int, y int
type Result = rec id int, sum int

const BURST int = 32
const ROUNDS int = 100000
const SLOW int = 50

-- Microseconds a cell is busy before it sends in a slow round trip, many
-- times what an end looks before it sleeps. A Job whose y it is is a slow
-- one.
const BUSY int = 500

-- The id of the Job that asks for the worker's count, and of its Result.
const LAST int = -1

-- The least int: from it, an end's count overflows a difference.
const LEAST int = -9223372036854775807 - 1

fn main = {
  use std.ring
  let mine, theirs = ring.make ()
  let _ = try spawn cell worker theirs
  var link = try ring.open mine
  for i in 0..BURST { assert ring.put link Job { id = i, x = i, y = i + 1 } }
  var sum = 0
  var r = Result { }
  for i in 0..BURST {
    assert ring.take link r
    assert r.id == i
    sum = sum + r.sum
  }
  print "ringlib: " BURST " results, sum " sum "\n"
  let freq = cpuHz ()
  let t0 = cpuTicks ()
  for i in 0..ROUNDS {
    assert ring.put link Job { id = i, x = i, y = 1 }
    assert ring.take link r
    assert r.sum == i + 1
  }
  let t = ns (cpuTicks () - t0) freq
  print "ringlib: " ROUNDS " round trips, " (t / ROUNDS) " ns each\n"
  let here = load int link.mine ring.NAP / ring.NAPS
  let there = std.atomic.load int link.theirs ring.NAP / ring.NAPS
  for i in 0..SLOW {
    busy ()
    assert ring.put link Job { id = i, x = i, y = BUSY }
    assert ring.take link r
    assert r.sum == i + BUSY
  }
  let slow = load int link.mine ring.NAP / ring.NAPS
  let naps = std.atomic.load int link.theirs ring.NAP / ring.NAPS - there
  print "ringlib: " SLOW " slow round trips, " (slow - here) " naps here and " naps " there\n"
  assert slow - here + naps >= SLOW / 2
  assert ring.put link Job { y = BUSY }
  for i in 0..ring.SLOTS + 1 { assert ring.put link Job { id = i, x = i, y = 1 } }
  let full = load int link.mine ring.NAP / ring.NAPS
  assert ring.take link r
  assert r.sum == BUSY
  for i in 0..ring.SLOTS + 1 {
    assert ring.take link r
    assert r.id == i && r.sum == i + 1
  }
  print "ringlib: " (ring.SLOTS + 1) " jobs put past a busy worker, " (full - slow) " naps\n"
  assert ring.put link Job { id = LAST }
  assert ring.take link r
  assert r.id == LAST
  print "ringlib: worker took " r.sum " jobs\n"
  assert !ring.take link r
  var lost = 0
  while ring.put link (Job { }) { lost = lost + 1 }
  print "ringlib: " lost " jobs put after the worker left\n"
  assert lost == ring.SLOTS
  let ours, bad = ring.make ()
  let _ = try spawn cell vandal bad
  var broken = try ring.open ours
  assert !ring.take broken r
  assert !ring.put broken Job { }
  print "ringlib: counts out of range read as closed\n"
  print "ringlib: ok\n"
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

fn busy = {
  let until = cpuTicks () + cpuHz () / 1000000 * BUSY
  while cpuTicks () < until { }
}

fn worker part std.ring.Part = {
  use std.ring
  var link = try ring.open part
  var n = 0
  var j = Job { }
  while ring.take link j && j.id != LAST {
    if j.y == BUSY then busy ()
    assert ring.put link Result { id = j.id, sum = j.x + j.y }
    n = n + 1
  }
  assert ring.put link Result { id = LAST, sum = n }
}

-- Its count of values taken first, so that main's put finds it once its
-- take found the count of values sent.
fn vandal part std.ring.Part = {
  var link = try std.ring.open part
  std.atomic.store link.mine std.ring.TAKEN LEAST
  std.atomic.store link.mine std.ring.SENT LEAST
}
