-- Exercise the gateway writer through the raw peer port. Leave the
-- reader stalled until a nonblocking submit reports a full ring.
global payload arr 1048576 byte

fn main = {
  let writer, reader = endpoint arr byte
  var out = sys.gateway.Output { channel = writer }
  for i in 0..payload.len { payload[i] = byte (i % 251) }
  var sent = 0
  while sent < 8192 {
    let result = std.mailbox.submit out.channel payload[0..4000]
    if result == -5 then break
    assert result == 0
    sent = sent + 1
  }
  assert sent < 8192
  print "port_room: stalled after " sent " pieces\n"
  for i in 0..8 { sys.gateway.emit out (u32 i) payload }
  let ack = try recv reader
  assert ack.len == 1 && ack[0] == 1
  print "port_room: ok\n"
}
