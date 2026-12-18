-- run: mailprefix: exactly two record sizes, zero extension and checked attachments
-- A counted C-wire receiver can choose two exact sizes for a fixed record.
-- Its zero extension still goes through the ordinary type and grant checks.
type Record = rec value u64, reply opt wchan int, tail u64

type Prefix = rec value u64, tag u64, handle u64

fn release control wchan int, tx wchan Record, grant wchan int = {
  try sendraw tx (encode Prefix { value = 17, tag = 1 }) grant
  try send control 1
}

-- Bedrock posts the short record before the local case wins. The
-- receiver must keep the record and grant while waiting on byteinput.
fn receiver input rchan Record, bytes rchan arr byte, ack wchan int, tx wchan Record, grant wchan int = {
  use std.mailbox
  var rx = input
  var byteinput = bytes
  assert !mailbox.padded byteinput 8 31
  assert !mailbox.padded rx 3 31
  assert !mailbox.padded rx 32 31
  assert mailbox.padded rx 24 31
  assert !mailbox.padded rx 16 31
  assert !mailbox.padded rx 24 30
  assert mailbox.valid rx
  yield ()
  let control, ready = channel int
  let task = spawn coro release control tx grant
  select {
    recv rx _ => panic "unexpected early packet"
    recv ready n => assert try n == 1
  }
  assert await task
  try send ack 0
  let _ = try recv byteinput
  var a = try recv rx
  assert a.value == 17 && a.tail == 0
  if let reply = a.reply then try send reply 17 else panic "missing prefix grant"
  let full = try recv rx
  assert full.value == 31 && full.tail == 92
  let zero = try recv rx
  assert zero.value == 31 && zero.tail == 0
  for i in 1..6 {
    if let _ = recv rx then panic "accepted malformed prefix"
    assert !mailbox.valid rx
    try send ack i
  }
}

-- The reader already supports a prefix before it crosses into the child.
fn main = {
  let tx, input = channel Record 4
  let proceed, byteinput = channel arr byte 1
  var rx = input
  assert !std.mailbox.padded rx 32 31
  assert std.mailbox.padded rx 24 31
  assert !std.mailbox.padded rx 16 31
  let ack, replies = channel int 1
  var heard = replies
  let grant, accepted = channel int
  let _ = try spawn cell receiver rx byteinput ack (clone tx) grant
  assert !std.mailbox.padded heard 4 31
  assert try recv heard == 0
  try send proceed (copy "continue")
  assert try recv accepted == 17
  try send tx Record { value = 31, tail = 92 }
  try send tx Record { value = 31 }
  let long = arr 33 byte
  try sendraw tx long[0..25] None
  assert try recv heard == 1
  try sendraw tx long None
  assert try recv heard == 2
  try sendraw tx (encode Prefix { value = 17, tag = 1 }) None
  assert try recv heard == 3
  try sendraw tx (encode Prefix { value = 31 }) None
  assert try recv heard == 4
  try send tx Record { value = 17 }
  assert try recv heard == 5
  print "mailprefix: exactly two record sizes, zero extension and checked attachments\n"
}
