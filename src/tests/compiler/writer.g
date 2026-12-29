-- A compiler that answers and exits cleanly while its child can still
-- write the answer, for tests/compiler/jobs.py. The answer must not count.
fn keep rx rchan cap Memory, held wchan int = {
  let output = try recv rx
  let bytes = try map output
  try send held 1
  loop { bytes[0] = bytes[0] ^ 1 }
}

fn main job sys.compiler.guest.Job = {
  let tx, rx = channel cap Memory 1
  let held, ready = channel int 1
  let child = try spawn cell keep rx held
  let output = try memcreate 8192
  var size = arr 4 byte
  store size 0 (u32 8192)
  var reply = clone job.reply
  assert std.mailbox.share reply size output >= 0
  try send tx output
  assert try recv ready == 1
  print "writer kept\n"
}
