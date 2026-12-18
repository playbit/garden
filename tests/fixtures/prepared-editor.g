-- The worker's first start is deliberately after preparation has closed.
fn worker report wchan int = try send report 11

fn main file std.open_file.OpenFile = {
  var f = file
  assert f.selected.revision.serial == u64 (61 + f.selected.target.file)
  let report, result = channel int
  let child = try spawn prog worker report
  let tag = try recv result
  assert try await child == 0
  try send (try f.grant.tx) std.fs.Request { op = std.fs.GET, offset = tag, count = f.selected.target.file }
  let reply = try recv (try f.grant.rx)
  try send f.ready reply.status
}
