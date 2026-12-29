-- A compiler that answers and exits cleanly but leaves its writer in a
-- second message, which nobody has taken, for tests/compiler/jobs.py.
-- The answer must not count while something can still write it.
type Job = rec input cap Memory, reply wchan cap Memory

fn main job Job = {
  var output = try memcreate 8192
  var size = arr 4 byte
  store size 0 (u32 8192)
  var reply = clone job.reply
  assert std.mailbox.share reply size output >= 0
  try send reply output
  print "writer kept\n"
}
