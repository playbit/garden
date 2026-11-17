-- tests.grow: growing a buffer byte to 1 MiB by push, timed with the counter
-- as tests/stack.c times its 1 MiB (docs/lang_plan.md A5,
-- docs/measurements/lang-a5-growable-values.md): first on RAM the cell has
-- never touched, where the host's
-- first touch is in the number; then after a trim, on the same pages, the
-- page-ins alone; then with the pages mapped, the cost of push itself.
-- Then every element read back by index, with a bounds check each, against
-- for over the buffer, which has none. Exit 0.
-- run: grow: 1048576 pushes on fresh RAM: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: grow: 1048576 pushes after a trim, the page-ins alone: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: grow: 1048576 pushes with the pages mapped: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: grow: 1048576 reads by index, a bounds check each: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: grow: 1048576 reads by for, no check: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: grow: ok

fn fill xs ref buffer byte, n int = { for i in 0..n { push xs 1; }; };

fn main = {
  let freq = hz ();
  if freq == 0 then panic "grow: CNTFRQ_EL0 is zero\n";
  let n = 1048576;
  var xs = buffer byte;
  let t0 = ticks ();
  fill xs n;
  let t1 = ticks ();
  report "pushes on fresh RAM" n (t1 - t0) freq;
  trim xs;
  let t2 = ticks ();
  fill xs n;
  let t3 = ticks ();
  report "pushes after a trim, the page-ins alone" n (t3 - t2) freq;
  xs = buffer byte;
  let t4 = ticks ();
  fill xs n;
  let t5 = ticks ();
  report "pushes with the pages mapped" n (t5 - t4) freq;
  var c = 0;
  let t6 = ticks ();
  for i in 0..n { if xs[i] == 1 then c = c + 1; };
  let t7 = ticks ();
  report "reads by index, a bounds check each" n (t7 - t6) freq;
  var d = 0;
  let t8 = ticks ();
  for b in xs { if b == 1 then d = d + 1; };
  let t9 = ticks ();
  report "reads by for, no check" n (t9 - t8) freq;
  assert c == n && d == n && xs.len == n;
  print "grow: ok\n";
  exit 0;
};

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq;

fn report what view byte, n int, ticks int, freq int = {
  let t = ns ticks freq;
  print "grow: " n " " what ": " ticks " ticks, " t " ns, " (t / n) "." (t % n * 100 / n / 10) (t % n * 100 / n % 10) " ns each\n";
};
