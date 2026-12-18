persist opens int

fn main input std.open_file.OpenFile = {
  var file = input
  assert file.selected.target.file == 10 + opens
  opens = opens + 1
  commit opens
  try send (try file.grant.tx) std.fs.Request { op = std.fs.GET, count = file.selected.target.file }
  let reply = try recv (try file.grant.rx)
  try send file.ready reply.status
}
