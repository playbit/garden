-- A compiler that answers and never ends, for tests/compiler/jobs.py. The
-- answer must not count.
fn main job sys.compiler.guest.Job = {
  let output = try memcreate 8192
  var size = arr 4 byte
  store size 0 (u32 8192)
  try sendraw job.reply size (Some output)
  loop { std.time.sleep 1000ms }
}
