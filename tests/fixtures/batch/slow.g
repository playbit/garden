-- batch.slow: a test to interrupt.
-- run: slow: began
-- run: slow: ended
fn main = {
  print "slow: began\n"
  std.time.sleep 20sec
  print "slow: ended\n"
}
