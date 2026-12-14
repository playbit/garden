-- Exercise the gateway writer through the raw peer port. Leave the
-- reader stalled until a nonblocking submit reports a full ring.
global payload arr 1048576 byte

fn write tx wchan arr byte, n int -> bool = send tx (copy payload[0..n])

fn choose tx wchan arr byte -> bool = {
  select {
    send tx (copy payload[0..2]) => true
    until (monotime () + 10sec) => false
  }
}

-- Fill the short remainder too, then park three clones on one
-- handle. Cancel the first while the reader is still stopped.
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
  var tail = 0
  while tail < 4000 {
    let result = std.mailbox.submit out.channel payload[0..1]
    if result == -5 then break
    assert result == 0
    tail = tail + 1
  }
  assert tail < 4000
  let large = spawn coro write (clone out.channel) 4000
  let small = spawn coro write (clone out.channel) 1
  let choice = spawn coro choose (clone out.channel)
  yield ()
  drop large
  yield ()
  print "port_room: stalled after " sent " pieces and " tail " bytes\n"
  assert try await small
  assert try await choice
  for i in 0..8 { sys.gateway.emit out (u32 i) payload }
  let ack = try recv reader
  assert ack.len == 1 && ack[0] == 1
  print "port_room: ok\n"
}
