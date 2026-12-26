-- The overlay binds read_one to one adapter and supplies A and B.
fn read_palette text str -> sys.home.look.Palette = {
  assert read_one text == OK
  palette_read
}

fn local_display = {
  let initial = read_palette A
  print "ready_ticks " (cpuTicks ()) "\n"
  trial.show initial
  var current = read_palette B
  let start = monotime ()
  for i in 0..trial.delivery.N {
    current = read_palette (if i % 2 == 0 then A else B)
  }
  let elapsed = (monotime () - start) / 1ns
  print "updates_ns " elapsed " count " trial.delivery.N "\n"
  trial.show current
}

fn checked_sender = {
  let start = cpuTicks ()
  let initial = read_palette A
  let tx, rx = channel sys.home.look.Palette
  let child = try spawn prog trial.delivery.live trial.delivery.Feed { initial, rx }
  try send tx (read_palette B)
  for i in 0..trial.delivery.N {
    try send tx (read_palette (if i % 2 == 0 then A else B))
  }
  drop tx
  assert try await child == 0
  print "start_ticks " start " hz " (cpuHz ()) "\n"
}
