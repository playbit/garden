-- tests.start_fail: a spawn waits for its cell's start, and fails when the
-- cell ended there (lang.md 4, "Cells"). First spawns whose READY is
-- behind messages the spawner has no room for yet: a reader spawned with
-- sixteen values of 1,000 bytes already queued on its channel, which come
-- unasked and fill its stash, spawns twenty cells of its own, one after
-- another, before it reads them, so that it must read each one's READY
-- from behind them, and each READY and ENDED it reads so leaves the
-- queue the room it took; then it reads all sixteen. Then a start that
-- fails. Every cell runs the globals' initializers before its entry, and
-- what a spawned cell makes is charged to its spawner's share of memory,
-- a half of the machine, 884 MiB a program on a machine of 2 GiB. The
-- initializer of probe makes an object of 500 MiB and drops it, which
-- every start so far had room for. Then main holds 500 MiB of its own
-- and spawns a worker, whose start makes the same object again, which
-- the share no longer has room for: the try ends that cell in its start,
-- and the spawn ends main with its line, after the worker's fault
-- record. The worker's body, which reads probe, so that the program has
-- it, never runs.
-- run: start_fail: the reader read 16000 bytes after 20 spawns behind them
-- run: start_fail: main holds 500 MiB and spawns a worker
-- run: probe:1 memcreate failed
-- run: (a fault record)
-- run: spawn cell worker: the cell ended in its start (faulted); Bedrock's lines above say how
-- run: (a fault record)

global probe int = {
  let m = try memcreate 524288000
  drop m
  1
}

fn main = {
  let tx, rx = channel arr byte 16
  let page = encode (arr 1000 byte)
  for _ in 0..16 { try send tx page }
  let done, count = channel int 1
  let r = try spawn cell reader rx done
  drop tx
  print "start_fail: the reader read " (try recv count) " bytes after 20 spawns behind them\n"
  drop r
  let _ = try memcreate 524288000
  print "start_fail: main holds 500 MiB and spawns a worker\n"
  let _ = try spawn cell worker
  panic "start_fail: the spawn of a cell that ended in its start returned\n"
}

fn reader rx rchan arr byte, done wchan int = {
  for _ in 0..20 { let _ = try spawn cell idle }
  var n = 0
  for v in rx { n = n + v.len }
  try send done n
}

fn idle = { }

fn worker = {
  print "start_fail: the worker's body ran, probe " probe "\n"
  panic "start_fail: a spawned cell ran past a start that had no room\n"
}
