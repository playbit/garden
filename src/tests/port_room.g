-- Exercise the gateway writer through the raw peer port. Leave the
-- reader stalled until a nonblocking submit reports a full ring.
global payload arr 1048576 byte

-- A leader turn of CHANGED hints, ROOT and one maximum frame.
const REPLY int = 64 * 56 + 88 + std.kvts.FRAME_MAX

fn write tx wchan arr byte, n int -> bool = send tx (copy payload[0..n])

fn choose tx wchan arr byte -> bool = {
  select {
    send tx (copy payload[0..2]) ok => ok
    until (monotime () + 10sec) => false
  }
}

-- Fill the short remainder too. A drain between submissions can
-- free more than one message. Park three clones on one handle and
-- cancel the first while the reader is still stopped.
-- The peer writes a burst before reading. Once it starts, finish a
-- maximum reply before reading the rest of its burst. Small writes
-- exhaust console descriptors before they can hide a short ring.
-- The host acknowledges the reply only after verifying every byte.
-- Its acknowledgement can arrive with the last bytes of the burst.
fn main startup cap Mailbox = {
  let writer, reader = std.mailbox.split arr byte startup
  var tx = writer
  for i in 0..payload.len { payload[i] = byte (i % 251) }
  var sent = 0
  while sent < 8192 {
    let result = std.mailbox.submit tx payload[0..4000]
    if result == -5 then break
    assert result == 0
    sent = sent + 1
  }
  assert sent < 8192
  var tail = 0
  while tail < payload.len {
    let result = std.mailbox.submit tx payload[0..1]
    if result == -5 then break
    assert result == 0
    tail = tail + 1
  }
  assert tail < payload.len
  let large = spawn coro write (clone tx) 4000
  let small = spawn coro write (clone tx) 1
  let choice = spawn coro choose (clone tx)
  yield ()
  drop large
  yield ()
  print "port_room: stalled after " sent " pieces and " tail " bytes, reply " REPLY "\n"
  assert try await small
  assert try await choice
  var out = sys.gateway.Output { channel = Some (clone tx) }
  for i in 0..8 { sys.gateway.emit out (u32 i) payload }
  let first = try recv reader
  var received = first.len
  var pos = 0
  while pos < REPLY {
    let n = if REPLY - pos < 128 then REPLY - pos else 128
    let offset = pos % payload.len
    assert send tx (copy payload[offset..offset + n])
    pos = pos + n
  }
  let total = 4 * payload.len + 1
  while received < total {
    let chunk = try recv reader
    received = received + chunk.len
    if received == total then assert chunk[chunk.len - 1] == 1
  }
  assert received == total
  print "port_room: ok\n"
}
