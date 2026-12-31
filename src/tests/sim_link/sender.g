-- The end that sends (tests.sim_link).
fn main startup cap Mailbox = {
  var g = grants startup
  var peer = std.quic.device.Address { port = 1000 }
  peer.ip[0] = 10
  peer.ip[3] = 2
  setup 0 (monotime ())
  var written = 0
  while !std.quic.streams.senddone std.quic.streams.table[0][0] {
    written = fill written
    turn g peer
  }
  print "sent " TOTAL " bytes, all acknowledged\n"
}
