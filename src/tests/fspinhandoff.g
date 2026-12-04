-- Source's working-tree port on a paired test disk. Interrupt the two
-- terminal pin handoffs, then close the first session during recovery.
fn main = {
  use std.fs
  let _, boot = endpoint sys.fs.Mount
  var m = try recv boot
  assert sys.fs.mount m == fs.Ok
  let interrupt = m.first == 53000
  var disconnect = !interrupt
  var withhold = m.first == 53300
  var withholdComplete = withhold
  var withholdRelease = withhold
  if !interrupt then sys.fs.epocharchive.fence = fs.Unavailable
  if let grants = m.source then for attachment in grants {
    var a = attachment
    assert a.scope == 1 && !a.payload
    if a.acknowledge then try send a.tx fs.Reply { }
    var scope = 0
    for request in a.rx {
      var q = request
      if disconnect && q.op == fs.GRANT_INFO then {
        disconnect = false
        print "fs: closed Source session during grant query\n"
        break
      }
      if withhold && q.op == fs.GRANT_INFO then {
        withhold = false
        print "fs: withheld replacement grant reply\n"
        continue
      }
      if withholdRelease && q.op == fs.RELEASE_SAVE then {
        withholdRelease = false
        print "fs: withheld release before applying " q.request.number "\n"
        continue
      }
      let terminal = q.op == fs.COMPLETE_SAVE || q.op == fs.RELEASE_SAVE
      var reply = fs.Reply { status = fs.Unavailable }
      if !interrupt || !terminal then reply = sys.fs.handle 1 a.scope scope q ""
      if withholdComplete && q.op == fs.COMPLETE_SAVE then {
        withholdComplete = false
        assert reply.status == fs.Ok
        print "fs: withheld completion after applying " q.request.number "\n"
        continue
      }
      if q.op == fs.GRANT_INFO && reply.status == fs.Unavailable then {
        print "fs: Source grant waited on membership\n"
        sys.fs.epocharchive.fence = fs.Ok
      }
      let accessible = !interrupt && q.op == fs.GRANT_INFO && reply.status == fs.Ok
      if terminal && reply.status == fs.Ok then print "fs: recovered pin handoff " q.request.number "\n"
      try send a.tx reply
      if accessible then print "fs: Source grant accessible\n"
    }
  }
}
