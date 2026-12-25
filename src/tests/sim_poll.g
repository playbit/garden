-- Works by timers for a while and then asks the clock again and again until
-- a millisecond has passed, which a simulated run's clock never does while
-- a cell runs (docs/sim.md). tests/sim/polled_clock.sim fails on it.
fn main = {
  for i in 1..4 {
    std.time.sleep 1ms
    print "slept " i " times\n"
  }
  let due = monotime () + 1ms
  while monotime () < due { }
  print "the clock moved\n"
}
