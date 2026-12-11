-- tests.co_grow: tests.grow's fill of a buffer byte to 1 MiB by push, inside
-- a coroutine started by spawn coro, on stacks the coroutine took from the free
-- list at its start (lang.md 3, "Stacks are a coroutine's"; docs/lang_plan.md
-- A6b, docs/measurements/lang-a6b-handles.md). Every stack address in the
-- coroutine is its base plus a number, which is what this measures against
-- grow.g's constant addresses: first on fresh pages, then after a trim, on
-- the same pages, then with the pages mapped, the cost of push itself. The
-- buffer's length comes back as the task's result. Exit 0.
-- run: co_grow: 1048576 pushes on fresh RAM: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: co_grow: 1048576 pushes after a trim, the page-ins alone: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: co_grow: 1048576 pushes with the pages mapped: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: co_grow: ok

fn fill xs ref buffer byte, n int = { for _ in 0..n { push xs 1 } }

fn grow n int, freq int -> int = {
  var xs = buffer byte
  let t0 = cpuTicks ()
  fill xs n
  let t1 = cpuTicks ()
  report "pushes on fresh RAM" n (t1 - t0) freq
  trim xs
  let t2 = cpuTicks ()
  fill xs n
  let t3 = cpuTicks ()
  report "pushes after a trim, the page-ins alone" n (t3 - t2) freq
  xs = buffer byte
  let t4 = cpuTicks ()
  fill xs n
  let t5 = cpuTicks ()
  report "pushes with the pages mapped" n (t5 - t4) freq
  xs.len
}

fn main = {
  let freq = cpuHz ()
  if freq == 0 then panic "co_grow: CNTFRQ_EL0 is zero\n"
  let n = 1048576
  let t = spawn coro grow n freq
  let len = try await t
  assert len == n
  print "co_grow: ok\n"
  exit 0
}

fn ns ticks int, freq int -> int = ticks / freq * 1000000000 + ticks % freq * 1000000000 / freq

fn report what str, n int, ticks int, freq int = {
  let t = ns ticks freq
  print "co_grow: " n " " what ": " ticks " ticks, " t " ns, " (t / n) "." (t % n * 100 / n / 10) (t % n * 100 / n % 10) " ns each\n"
}
