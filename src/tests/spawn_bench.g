-- tests.spawn_bench: what a spawn takes to its cell's start, named and
-- unnamed (docs/lang.md 4, "Cells"; docs/lang_plan.md A8g; the numbers
-- of docs/measurements/lang-a8g-spawn-names.md). Twenty spawns of a
-- function that reaches no root, which names no cell and reads no table,
-- then twenty under one name of a function that reads the program's root,
-- each from its own table: the first makes the table and commits an entry
-- into it, the others read the entry. Each spawn is timed by ticks from
-- before it to after it, which is the cell's start done, and each cell is
-- waited for to its end, the close of its channel, so that every spawn
-- after the first is into the slot the one before left.
-- For A8e, a final series alternates an ordinary and a bound read under
-- the same name. Both return 1. Drop the warm-up pair, average the next 20.
-- run: spawn_bench: unnamed: the first <us> us, the next <us> us, then 18 of <us> us on average, the longest <us> us
-- run: spawn_bench: named: the first <us> us, then 19 of <us> us on average, the longest <us> us

persist count int

fn main = {
  let freq = cpuHz ()
  var first = 0
  var second = 0
  var rest = 0
  var worst = 0
  for i in 0..20 {
    let tx, rx = channel int
    let t0 = cpuTicks ()
    let _ = try spawn cell idle tx
    let t = ns (cpuTicks () - t0) freq
    if i == 0 then first = t else if i == 1 then second = t else {
      rest = rest + t
      if t > worst then worst = t
    }
    assert try recv rx == 0
    for _ in rx { }
  }
  print "spawn_bench: unnamed: the first " (first / 1000) " us, the next " (second / 1000) " us, then 18 of " (rest / 18000) " us on average, the longest " (worst / 1000) " us\n"
  rest = 0
  worst = 0
  for i in 0..20 {
    let tx, rx = channel int
    let t0 = cpuTicks ()
    let _ = try spawn cell reader "fred" tx
    let t = ns (cpuTicks () - t0) freq
    if i == 0 then first = t else {
      rest = rest + t
      if t > worst then worst = t
    }
    assert try recv rx == 1
    for _ in rx { }
  }
  print "spawn_bench: named: the first " (first / 1000) " us, then 19 of " (rest / 19000) " us on average, the longest " (worst / 1000) " us\n"
  count = 1
  commit count
  var plain = 0
  var bound = 0
  for i in 0..21 {
    let a, ra = channel int
    let ta = cpuTicks ()
    let _ = try spawn cell reader "fred" a
    if i > 0 then plain = plain + ns (cpuTicks () - ta) freq
    assert try recv ra == 1
    for _ in ra { }
    let b, rb = channel int
    let tb = cpuTicks ()
    let _ = try spawn cell snapshot.reader "fred" b in shared
    if i > 0 then bound = bound + ns (cpuTicks () - tb) freq
    assert try recv rb == 1
    for _ in rb { }
  }
  print "spawn_bench: 20 pairs through CELL_READY, named " (plain / 20000) " us, bound " (bound / 20000) " us\n"
  exit 0
}

fn idle out wchan int = { try send out 0 }

-- The cell's count, its table's entry, made at its first start.
fn reader out wchan int = {
  if count == 0 then {
    count = 1
    commit count
  }
  try send out count
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq
