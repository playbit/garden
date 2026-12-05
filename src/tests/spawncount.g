-- tests.spawncount: persistent roots in spawned cells (docs/lang.md 3,
-- "Persistent roots", and 4, "Actors"; docs/lang_plan.md A8g). The
-- program's one fixed-size root, count, is each cell's own: the program's
-- cell keeps it in its table, and a cell spawned under the name fred keeps
-- it in fred's, the spawner's name and ".fred", counted across boots beside
-- the spawner's. A second spawn under the name while fred lives is None;
-- once fred has ended, which the close of its channel says, a spawn under
-- the name finds what fred kept. keeper, spawned with no name given, is
-- named by the last word of its namespace, "spawncount", and keeps a root
-- that is an object, a buffer of every boot's count. Four workers reach no
-- root, have no name and no table, and run as any spawn did before names.
-- Every spawn's time to its start is printed.
-- run: spawncount: main 1
-- run: spawncount: fred 1, spawned in <us> us
-- run: spawncount: a second fred refused while the first lives
-- run: spawncount: fred 2 after the first ended, spawned in <us> us
-- run: spawncount: keeper's log holds 1, spawned in <us> us
-- run: spawncount: 4 workers, sum 30, spawned in <us> us
-- run: spawncount: main 2, on the next boot, fred 3 and 4, keeper's log 2

persist count int
persist log buffer int

fn main = {
  count = count + 1
  commit count
  print "spawncount: main " count "\n"
  let hold, wait = channel int
  let tx, rx = channel int
  var began = monotime ()
  let _ = try spawn cell counter "fred" tx wait
  var t = monotime () - began
  print "spawncount: fred " (try recv rx) ", spawned in " (t / 1us) " us\n"
  let _, wait2 = channel int
  let tx2, _ = channel int
  if let _ = spawn cell counter "fred" tx2 wait2 then {
    panic "spawncount: a second fred while the first lives\n"
  } else print "spawncount: a second fred refused while the first lives\n"
  drop hold
  for _ in rx { panic "spawncount: fred sent twice\n" }
  let hold3, wait3 = channel int
  let tx3, rx3 = channel int
  began = monotime ()
  let _ = try spawn cell counter "fred" tx3 wait3
  t = monotime () - began
  print "spawncount: fred " (try recv rx3) " after the first ended, spawned in " (t / 1us) " us\n"
  drop hold3
  let ktx, krx = channel int
  began = monotime ()
  let _ = try spawn cell keeper ktx
  t = monotime () - began
  let n = try recv krx
  print "spawncount: keeper's log holds " n ", spawned in " (t / 1us) " us\n"
  let done, results = channel int 8
  began = monotime ()
  let _ = try spawn cell worker 1 (clone done)
  let _ = try spawn cell worker 2 (clone done)
  let _ = try spawn cell worker 3 (clone done)
  let _ = try spawn cell worker 4 done
  t = monotime () - began
  var sum = 0
  for v in results { sum = sum + v }
  print "spawncount: 4 workers, sum " sum ", spawned in " (t / 4us) " us\n"
  exit 0
}

-- fred: its own count, one more each start, committed and sent, then it
-- waits until its spawner lets it end.
fn counter out wchan int, wait rchan int = {
  count = count + 1
  commit count
  try send out count
  for _ in wait { }
  exit 0
}

-- keeper: one element more in its log each start, the log's length sent.
fn keeper out wchan int = {
  push log (log.len + 1)
  commit log
  try send out log.len
}

fn worker n int, out wchan int = { try send out (n * n) }
