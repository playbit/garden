-- Source's working-tree port on a paired test disk. Interrupt the two
-- terminal pin handoffs or retire a bound session during a resource launch.
fn main = {
  use std.fs
  let _, boot = endpoint sys.fs.Mount
  var m = try recv boot
  assert sys.fs.mount m == fs.Ok
  let interrupt = m.first == 53000
  let launch = m.first == 53300
  var mapped = false
  var renewed = false
  var disconnect = !interrupt && !launch
  if disconnect then sys.fs.epocharchive.fence = fs.Unavailable
  if let grants = m.source then for attachment in grants {
    var a = attachment
    assert a.scope == 1 && !a.payload
    if a.acknowledge then try send a.tx fs.Reply { }
    var scope = 0
    for request in a.rx {
      var q = request
      if launch && mapped && !renewed && q.op == fs.GRANT_INFO then {
        renewed = true
        print "fs: retired Source grant during resource launch\n"
        try send a.tx fs.Reply { status = fs.Stale }
        break
      }
      if disconnect && q.op == fs.GRANT_INFO then {
        disconnect = false
        print "fs: closed Source session during grant query\n"
        break
      }
      let terminal = q.op == fs.COMPLETE_SAVE || q.op == fs.RELEASE_SAVE
      var reply = fs.Reply { status = fs.Unavailable }
      if !interrupt || !terminal then reply = sys.fs.handle 1 a.scope scope q ""
      if q.op == fs.RETAINED_MAP && reply.status == fs.Ok then mapped = true
      if q.op == fs.GRANT_INFO && reply.status == fs.Unavailable then {
        print "fs: Source grant waited on membership\n"
        sys.fs.epocharchive.fence = fs.Ok
      }
      if terminal && reply.status == fs.Ok then print "fs: recovered pin handoff " q.request.number "\n"
      try send a.tx reply
    }
  }
}
