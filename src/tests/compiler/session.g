-- A real session against the filesystem service. The grant carries
-- both private channels. The packed request contains the name bytes.
fn main output wchan std.fs.Attach = {
  use std.fs
  let writer, requests = channel fs.Request 1
  let replies, reader = channel fs.Reply 1
  try send output fs.Attach { rx = requests, tx = replies, acknowledge = true, scope = 1 }
  let ready = try recv reader
  assert ready.status == fs.Ok
  try send writer fs.Request { op = fs.OPEN, mode = fs.READ, path = "not-created" }
  let reply = try recv reader
  assert reply.status == fs.Missing
  print "session: missing\n"
}
