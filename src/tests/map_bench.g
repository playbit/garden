-- tests.map_bench: what a map of a Memory capability costs in the language,
-- the first of a handle and again (docs/lang.md 2, "The ABI, generated"):
-- each asks Bedrock and installs the object's pages, which is why a program
-- that uses an object again keeps its view. For objects of one page,
-- 64 KiB, 1 MiB, a client's ring, and 4 MiB: the first map of a new
-- handle, then ROUNDS maps of the same handle, timed with the counter.
-- run: map_bench: 4096 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: map_bench: 65536 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: map_bench: 1048576 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: map_bench: 4194304 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: map_bench: ok

const ROUNDS int = 10000

fn main = {
  let freq = cpuHz ()
  if freq == 0 then panic "map_bench: CNTFRQ_EL0 is zero\n"
  bench 4096 freq
  bench 65536 freq
  bench 1048576 freq
  bench 4194304 freq
  print "map_bench: ok\n"
  exit 0
}

fn bench size int, freq int = {
  let m = try memcreate size
  let t0 = cpuTicks ()
  let first = try map m
  let t1 = cpuTicks ()
  if first.len != size then panic "map_bench: the first map has another size\n"
  var n = 0
  let t2 = cpuTicks ()
  for _ in 0..ROUNDS { if let v = map m then n = n + v.len }
  let t3 = cpuTicks ()
  if n != ROUNDS * size then panic "map_bench: a map again was refused or has another size\n"
  let t = ns (t3 - t2) freq
  print "map_bench: " size " bytes: the first map " (ns (t1 - t0) freq) " ns, again " (t / ROUNDS) "." (t % ROUNDS * 100 / ROUNDS / 10) (t % ROUNDS * 100 / ROUNDS % 10) " ns each, " ROUNDS " rounds\n"
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq
