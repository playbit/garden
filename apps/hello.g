-- apps/hello.g: the first app and the M0 benchmark, the twin of the C
-- apps/hello.c beside it (docs/project.md 4, docs/lang_plan.md A4): the greeting,
-- 1,000,000 synchronous NOPs, 1,000 batches of 1,000 pushed NOPs with one
-- doorbell each, both timed with the counter and cross-checked against
-- the host's CLOCK, then exit 0. A NOP whose result is read is one slot
-- and one doorbell; a loop of NOPs whose results are not read is pushed
-- and flushed after the loop (lang.md 2, "The ABI, generated").
-- run: hello from cell
-- run: sync: 1000000 ops in <ms> ms (CLOCK says <ms> ms): <ns> ns per round trip
-- run: batched: 1000000 ops in <ms> ms (CLOCK says <ms> ms): <ns> ns per op
-- run: counter frequency: 24000000 Hz
fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;
fn report name view byte, ops int, ticks int, freq int, clock int, unit view byte = {
  let t = ns ticks freq;
  print name ": " ops " ops in " (t / 1000000) " ms (CLOCK says " (clock / 1000000) " ms): " (t / ops) " ns " unit "\n";
};
fn main = {
  write "hello from cell\n";
  let freq = hz ();
  if freq == 0 then panic "hello: CNTFRQ_EL0 is zero\n";
  let n = 1000000;
  let c0 = clock ();
  let t0 = ticks ();
  for i in 0..n { assert nop () == 0; };
  let t1 = ticks ();
  let c1 = clock ();
  report "sync" n (t1 - t0) freq (c1 - c0) "per round trip";
  let batches = 1000;
  let size = 1000;
  let c2 = clock ();
  let t2 = ticks ();
  for b in 0..batches { for i in 0..size { nop (); }; };
  let t3 = ticks ();
  let c3 = clock ();
  report "batched" (batches * size) (t3 - t2) freq (c3 - c2) "per op";
  print "counter frequency: " freq " Hz\n";
  exit 0;
};
