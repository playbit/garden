-- tests.mapbench: what a map of a Memory capability costs in the language,
-- the first of a handle and again (docs/lang.md 2, "The ABI, generated"):
-- each asks sv and installs the object's pages, which is why a program
-- that uses an object again keeps its view. For objects of one page,
-- 64 KiB, 1 MiB, a client's ring, and 4 MiB: the first map of a new
-- handle, then ROUNDS maps of the same handle, timed with the counter.
-- run: mapbench: 4096 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: mapbench: 65536 bytes: ... (a line a size, four)
-- run: mapbench: ok

const ROUNDS int = 10000;

fn main = {
  let freq = hz ();
  if freq == 0 then panic "mapbench: CNTFRQ_EL0 is zero\n";
  bench 4096 freq;
  bench 65536 freq;
  bench 1048576 freq;
  bench 4194304 freq;
  print "mapbench: ok\n";
  exit 0;
};

fn bench size int, freq int = {
  let m = try memcreate size;
  let t0 = ticks ();
  let first = try map m;
  let t1 = ticks ();
  if first.len != size then panic "mapbench: the first map has another size\n";
  var n = 0;
  let t2 = ticks ();
  for i in 0..ROUNDS { if let v = map m then n = n + v.len; };
  let t3 = ticks ();
  if n != ROUNDS * size then panic "mapbench: a map again was refused or has another size\n";
  let t = ns (t3 - t2) freq;
  print "mapbench: " size " bytes: the first map " (ns (t1 - t0) freq) " ns, again " (t / ROUNDS) "." (t % ROUNDS * 100 / ROUNDS / 10) (t % ROUNDS * 100 / ROUNDS % 10) " ns each, " ROUNDS " rounds\n";
};

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;
