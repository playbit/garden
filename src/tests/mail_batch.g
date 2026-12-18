-- run: mail_batch: checked inputs and each buffered, pending, full and closed send
-- Submit one buffered and fifteen pending messages to a one-place
-- channel, then observe a full queue and a closed receiver.
fn consume input rchan arr byte, start rchan int, ack wchan int = {
  try send ack 0
  assert try recv start == 1
  for i in 0..16 {
    let bytes = try recv input
    assert bytes.len == 1 && int bytes[0] == i
  }
  drop input
  try send ack 1
}

-- A Memory mapping takes the staging path. Its entries still carry
-- their own result and arrive as separate byte messages in index order.
-- Mailbox operations place the queue in Bedrock from creation. Check a
-- complete round trip before moving the reader, then fill the queue only
-- after the consumer has imported it and is waiting for the start signal.
fn main = {
  use std.mailbox
  let output, input = channel arr byte 1
  var tx = output
  var data = arr 16 byte
  var results = arr 16 int
  results[0] = 42
  let proceed, start = channel int 1
  let ack, seen = channel int 1
  assert !mailbox.submit_many tx data 0 results
  assert !mailbox.submit_many tx data 1 results[0..15]
  assert results[0] == 42
  data[0] = byte 42
  assert mailbox.submit_many tx data[0..1] 1 results[0..1]
  assert results[0] == 0
  let first = try recv input
  assert first.len == 1 && first[0] == 42
  let _ = try spawn cell consume input start ack
  assert try recv seen == 0
  let mem = try memcreate 4096
  let mapped = try map mem
  for i in 0..16 { mapped[i] = byte i }
  assert mailbox.submit_many tx mapped[0..15] 1 results[0..15]
  assert results[0] == 0
  for i in 1..15 { assert results[i] > 0 }
  data[0] = byte 15
  assert mailbox.submit_many tx data[0..2] 1 results[0..2]
  assert results[0] > 0 && results[1] == -5
  assert mailbox.submit_many tx data[0..2] 1 results[0..2]
  assert results[0] == -5 && results[1] == -5
  try send proceed 1
  assert try recv seen == 1
  assert mailbox.submit_many tx data[0..2] 1 results[0..2]
  assert results[0] == -8 && results[1] == -8
  print "mail_batch: checked inputs and each buffered, pending, full and closed send\n"
}
