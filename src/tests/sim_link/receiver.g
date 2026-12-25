-- The end that hears (tests.sim_link).
-- The sender still needs the last acknowledgement, whatever the link loses.
-- So this end stays until the connection has been idle for 30 s.
fn main startup cap Mailbox = {
  var g = grants startup
  var peer = std.quic.device.Address { port = 1000 }
  peer.ip[0] = 10
  peer.ip[3] = 1
  setup 1 (monotime ())
  var read = 0
  var ended = false
  while !ended {
    turn g peer
    let place, over = drain read
    read = place
    ended = over
  }
  assert read == TOTAL
  print "received the end after " read " bytes\n"
  while conn.result == std.quic.Ok { turn g peer }
}
