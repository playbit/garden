-- Starts two cells in turn once the GPU's has ended. Each gets its slot and
-- ends without ending its line (tests/sim/gpu_end.sim).
fn worker id int = {
  std.time.sleep 100ms
  print "worker " id
}

fn main = {
  std.time.sleep 1sec
  for i in 1..3 {
    let cell = try spawn cell worker i
    assert try await cell == 0
  }
}
