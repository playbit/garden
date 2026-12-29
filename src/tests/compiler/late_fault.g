-- A compiler that answers and then faults, for tests/compiler/jobs.py.
-- The answer must not count.
fn main job sys.compiler.guest.Job = {
  try send job.reply (copy "an answer before the fault")
  panic "late fault\n"
}
