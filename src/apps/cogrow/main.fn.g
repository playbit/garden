-- apps.cogrow: apps.grow's fill of a vec byte to 1 MiB by push, inside
-- a coroutine started by go, on stacks the coroutine took from the free
-- list at its start (lang.md 3, "Stacks are a coroutine's"; docs/lang_plan.md
-- A6b, docs/measurements/lang-a6b-handles.md). Every stack address in the
-- coroutine is its base plus a number, which is what this measures against
-- grow.g's constant addresses: first on fresh pages, then after a trim, on
-- the same pages, then with the pages mapped, the cost of push itself. The
-- vec's length comes back as the task's result. Exit 0.
-- run: cogrow: 1048576 pushes on fresh RAM: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: cogrow: 1048576 pushes after a trim, the page-ins alone: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: cogrow: 1048576 pushes with the pages mapped: <ticks> ticks, <ns> ns, <n.nn> ns each
-- run: cogrow: ok
fn main = {
  let freq = hz ();
  if freq == 0 then panic "cogrow: CNTFRQ_EL0 is zero\n";
  let n = 1048576;
  let t = go grow n freq;
  let len = try await t;
  assert len == n;
  print "cogrow: ok\n";
  exit 0;
};
