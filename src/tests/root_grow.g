-- tests.root_grow: tests.grow's megabyte of push on a persistent root, an
-- object of its own (docs/lang_plan.md A8b), timed with the counter: the
-- root is emptied and filled to the end of its block 0, then 1 MiB is
-- pushed into the blocks after it, first where the space has none yet, so
-- that each block is a fault, a grow, a map and Bedrock's first load of a zero
-- block; committed with SYNC, block 0 with it; then emptied and pushed
-- over the same blocks, mapped, loaded and clean since the commit, so that
-- the first write to each page is the host's to track; then once more,
-- the pages written already; and committed again (docs/measurements/lang-a8b-growable-roots.md). Run with
-- incognito=1, so that every run's blocks are new. Exit 0.
-- run: root_grow: 1048576 pushes on fresh blocks: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: root_grow: commit of them with block 0: <ticks> ticks, <ns> ns
-- run: root_grow: 1048576 pushes on mapped blocks, clean since the commit: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: root_grow: 1048576 pushes on mapped blocks, written since the commit: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: root_grow: commit of them: <ticks> ticks, <ns> ns
-- run: root_grow: ok

persist xs buffer byte

-- tests.grow's fill, the buffer by reference, so that the loops are one.
fn fill xs ref buffer byte, n int = { for _ in 0..n { push xs 1 } }

-- the header's 64 bytes and the length's 8 before the first element
fn main = {
  let freq = cpuHz ()
  if freq == 0 then panic "root_grow: CNTFRQ_EL0 is zero\n"
  let n = 1048576
  let head = 2097152 - 72
  xs = buffer byte
  fill xs head
  let t0 = cpuTicks ()
  fill xs n
  let t1 = cpuTicks ()
  report "pushes on fresh blocks" n (t1 - t0) freq
  let t2 = cpuTicks ()
  commit xs
  let t3 = cpuTicks ()
  once "commit of them with block 0" (t3 - t2) freq
  xs = buffer byte
  fill xs head
  let t4 = cpuTicks ()
  fill xs n
  let t5 = cpuTicks ()
  report "pushes on mapped blocks, clean since the commit" n (t5 - t4) freq
  xs = buffer byte
  fill xs head
  let t8 = cpuTicks ()
  fill xs n
  let t9 = cpuTicks ()
  report "pushes on mapped blocks, written since the commit" n (t9 - t8) freq
  let t6 = cpuTicks ()
  commit xs
  let t7 = cpuTicks ()
  once "commit of them" (t7 - t6) freq
  assert xs.len == head + n
  print "root_grow: ok\n"
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

fn report what str, n int, ticks int, freq int = {
  let t = ns ticks freq
  print "root_grow: " n " " what ": " ticks " ticks, " t " ns, " (t / n) "." (t % n * 100 / n / 10) (t % n * 100 / n % 10) " ns each\n"
}

fn once what str, ticks int, freq int = print "root_grow: " what ": " ticks " ticks, " (ns ticks freq) " ns\n"
