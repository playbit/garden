-- Stop the waiting child through the gateway. The parent keeps the Cell.
fn child = std.time.sleep 60sec

fn main = {
  let worker = try spawn cell child
  print "cell_stop: waiting\n"
  assert try await worker == std.cell.STOPPED
  print "cell_stop: ok\n"
}
