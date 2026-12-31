-- batch.fault: a test whose assertion fails.
-- run: fault: 2 + 2 is 4
fn main = {
  print "fault: before the assertion\n"
  let n = cpuTicks () - cpuTicks ()
  assert n == 5
}
