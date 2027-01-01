-- Home whose person presses Run Test twice after signing in. An input
-- script would do for the press, but it turns the build port off.
-- tests/hosted-ap.py supplies everything else.
fn main boot rchan std.gateway.Boot = {
  let _ = spawn coro person
  sys.home.drawings.main boot
}

fn person = {
  use sys.home
  while home.workers.generation == 0 || home.sign_in.name.len == 0 { std.time.sleep 100ms }
  let first = home.workers.generation
  press "a run"
  press "a run whose connection drops"
  -- The service's own list, asked for after both.
  let after = monotime ()
  while !home.workers.listed || home.workers.looked < after { std.time.sleep 100ms }
  assert home.workers.rows.len == 2
  print "placed: the service lists two workers\n"
  while home.workers.generation == first || home.sign_in.name.len == 0 { std.time.sleep 100ms }
  while !home.workers.listed { std.time.sleep 100ms }
  assert home.workers.rows.len == 0 && home.workers.current () < 0
  print "placed: another account sees none of it\n"
}

fn press name str = {
  use sys.home.workers
  let k = workers.jobs.len
  workers.start workers.generation (arr 16 byte)
  while workers.jobs.len == k && !workers.failed { std.time.sleep 20ms }
  if workers.failed then print "placed: failed: " workers.reason "\n"
  assert !workers.failed
  while workers.jobs[k].ran == workers.Unsent { std.time.sleep 20ms }
  print "placed: " name ": launched\n"
  while !workers.finished (ref workers.jobs[k]) { std.time.sleep 20ms }
  let j = ref workers.jobs[k]
  print "placed: " name ": ran " (u32 j.ran) " code " j.result.code " used " j.worker.cpums " CPU-ms\n"
  assert j.ran == workers.Finished && std.compute.passed (ref j.result) && std.ap.equal j.result.output[0..15] "hello from cell"
  assert j.worker.state == sys.hosting.Ended && j.worker.reason == sys.hosting.RELEASED
}
