-- Dispatch through the mounted filesystem with a cut between its durable
-- close and the send of that request's reply. The client remains blocked.
fn main boot rchan sys.fs.Mount = {
  use sys.fs
  var m = try recv boot
  if let storage = m.archive then { assert recordmount storage == 0 } else panic "missing archive"
  fs.initialize m
  assert fs.archive.restore fs.GENERATIONS == std.fs.Ok
  for attachment in m.root {
    var a = attachment
    assert a.access == std.fs.Ordinary && a.scope == 1
    if a.acknowledge then try send a.tx std.fs.Reply { }
    var scope = 0
    for request in a.rx {
      var q = request
      var gate = fs.membership.journal.Gate { }
      let reply = fs.handle 1 0 a.scope scope fs.history.len q "" gate
      if q.op == std.fs.CLOSE && q.request.number == 2 then {
        assert reply.status == std.fs.Ok
        print "fs: durable replacement before reply\n"
        blobs.stop ()
      }
      try send a.tx reply
    }
  }
}
