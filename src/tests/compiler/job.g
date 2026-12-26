-- Exercise the same boot interface as the compiler cell.
fn worker job sys.compiler.guest.Job = {
  let input = map slice byte job.input
  assert input.len == 4096
  try send job.reply (copy "ok")
}

fn main = {
  let memory = try memcreate 4096
  let reply, output = channel arr byte
  let child = try spawn prog worker sys.compiler.guest.Job { memory, reply }
  let result = try recv output
  assert result.len == 2 && result[0] == 111 && result[1] == 107
  assert try await child == 0
  print "job: memory and reply passed\n"
}
