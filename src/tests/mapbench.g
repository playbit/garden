-- tests.mapbench: what a map of a Memory capability costs in the language,
-- the first of a handle and again (docs/lang.md 2, "The ABI, generated").
-- For objects of one page, 64 KiB, 1 MiB, a client's ring, and 4 MiB, the
-- compositor's tree: the first map of a new handle, then ROUNDS maps of
-- the same handle, timed with the counter. Then the case a cache of
-- mappings must not get wrong: an object mapped and dropped, and a smaller
-- one made after it, whose handle sv may give the dropped one's slot under
-- another generation; the second's view has its own size and bytes.
-- run: mapbench: 4096 bytes: the first map <ns> ns, again <n.nn> ns each, 10000 rounds
-- run: mapbench: 65536 bytes: ... (a line a size, four)
-- run: mapbench: a dropped handle's map is not the next object's
-- run: mapbench: ok

const ROUNDS int = 10000;

fn main = {
  let freq = hz ();
  if freq == 0 then panic "mapbench: CNTFRQ_EL0 is zero\n";
  bench 4096 freq;
  bench 65536 freq;
  bench 1048576 freq;
  bench 4194304 freq;
  reused ();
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

fn reused = {
  let a = try memcreate 1048576;
  if let va = map a then va[0] = 1 else panic "mapbench: map refused\n";
  drop a;
  let b = try memcreate 4096;
  let vb = try map b;
  if vb.len != 4096 then panic "mapbench: the new handle's map is the dropped one's\n";
  if vb[0] != 0 then panic "mapbench: the new object's bytes are the dropped one's\n";
  vb[0] = 2;
  let again = try map b;
  if again.len != 4096 || again[0] != 2 then panic "mapbench: the map again is another object's\n";
  print "mapbench: a dropped handle's map is not the next object's\n";
};

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;
