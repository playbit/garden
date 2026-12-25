-- Starts a cell once the GPU's has ended, which gets its slot
-- (tests/sim/gpu_end.sim).
fn worker = {
  std.time.sleep 100ms
  print "in a slot that was free\n"
}

fn main = {
  std.time.sleep 1sec
  let cell = try spawn cell worker
  assert try await cell == 0
}
