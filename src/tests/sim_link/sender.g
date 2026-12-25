-- The end that sends (tests.sim_link).
fn main startup cap Mailbox = {
  use std.quic
  var g = grants startup
  var peer = quic.device.Address { port = 1000 }
  peer.ip[0] = 10
  peer.ip[3] = 2
  setup 0 (monotime ())
  var written = 0
  while !conn.stream.slots[0].finacked || conn.stream.slots[0].acked != TOTAL {
    written = fill written
    turn g peer
  }
  print "sent " TOTAL " bytes, all acknowledged\n"
}
