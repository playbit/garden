-- What a simulated run decides for a program: when timers fire, which cell
-- runs first, random bytes and the wall clock (docs/sim.md).
--   python3 tools/sim.py run tests/sim/clock.sim
const CELLS int = 3

-- Two rounds. In the first every cell waits for one instant, in the second
-- each for one of its own.
fn worker id int, output wchan int = {
  std.time.sleep 5ms
  try send output id
  var dice = arr 2 byte
  assert randombytes dice
  std.time.sleep (int (load u16 dice 0) * 1us)
  try send output id
}

fn main = {
  print "wall " (walltime () / 1000000000) "\n"
  let output, inbox = channel int CELLS
  var workers = arr CELLS opt cell
  for i in 0..CELLS { workers[i] = spawn cell worker i (clone output) }
  let start = monotime ()
  for _ in 0..2 * CELLS {
    let id = try recv inbox
    print "worker " id " after " ((monotime () - start) / 1us) " us\n"
  }
  print "ok\n"
}
