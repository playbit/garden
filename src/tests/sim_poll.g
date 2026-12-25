-- Works by timers for a while and then asks for what never comes, again and
-- again, without a wait. tests/sim/polled_clock.sim fails on it.
fn main = {
  for i in 1..4 {
    std.time.sleep 1ms
    print "slept " i " times\n"
  }
  let due = monotime () + 1ms
  while monotime () < due { }
  print "a millisecond passed\n"
  while walltime () > 0 { }
}
