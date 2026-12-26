-- The only argument of the fixed program is the reviewed value.
fn fixed p sys.home.look.Palette = {
  assert trial.accept p
  print "ready_ticks " (cpuTicks ()) "\n"
  trial.show p
}

type Feed = rec initial sys.home.look.Palette, updates rchan sys.home.look.Palette

const N int = 1000

fn live feed Feed = {
  var current = feed.initial
  fixed current
  var count = 0
  var applied = 0
  var start = monotime ()
  var elapsed = 0
  for next in feed.updates {
    if trial.accept next then {
      current = next
      applied = applied + 1
    }
    count = count + 1
    -- Time the next N replacements after one warm-up.
    if count == 1 then start = monotime ()
    if count == N + 1 then elapsed = int ((monotime () - start) / 1ns)
  }
  if count > N then print "updates_ns " elapsed " count " N " received " count " applied " applied "\n"
  trial.show current
}

fn start_fixed = {
  let start = cpuTicks ()
  let p = trial.reviewed ()
  let child = try spawn prog fixed p
  assert try await child == 0
  print "start_ticks " start " hz " (cpuHz ()) "\n"
}

fn start_live = {
  let start = cpuTicks ()
  let p = trial.reviewed ()
  let tx, rx = channel sys.home.look.Palette
  let child = try spawn prog live Feed { p, rx }
  var linked = p
  linked.highlight = linked.accent
  try send tx linked
  for i in 0..N { try send tx (if i % 2 == 0 then p else linked) }
  var bad = p
  bad.text = 0x777777
  bad.window = 0x777777
  try send tx bad
  bad = p
  bad.accent = 0x1000000
  try send tx bad
  drop tx
  assert try await child == 0
  print "start_ticks " start " hz " (cpuHz ()) "\n"
}
