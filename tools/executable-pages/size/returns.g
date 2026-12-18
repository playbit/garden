-- Cycle through all four exits. Each result contributes to the checksum.
fn pick n int -> int = {
  if n == 0 then return 1
  if n == 1 then return 2
  if n == 2 then return 3
  4
}
fn main = {
  var sum = 0
  let t = cpuTicks ()
  for i in 0..10000000 { sum = sum + pick (i % 4) }
  let ticks = cpuTicks () - t
  assert sum == 25000000
  print "returns " ticks " " (cpuHz ()) "\n"
}
