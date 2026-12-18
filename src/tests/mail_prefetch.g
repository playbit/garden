-- run: mail_prefetch: maximum byte window and queued reply with Memory, in both orders
-- A separate cross-cell reply can arrive while a byte reader reserves 16
-- messages. It must fit in the ordinary stash whichever reader reserves first.
type Reply = rec value int, memory opt cap Memory, bytes arr 3968 byte

-- The raw sender posts to the parked reader without dispatching the select
-- as a typed send in the same cell would. The Memory slot travels separately.
type Wire = rec
  value int,
  tag u64,
  handle u64,
  bytes arr 3968 byte

fn release control wchan int, reply wchan Reply = {
  let mem = try memcreate 4096
  try sendraw reply (encode Wire { value = 42, tag = 1 }) mem
  try send control 1
}

-- The reply uses the parked case's credit before the local case wins.
-- Its Memory grant must still fit in the stash beside the byte window.
fn peer grants rchan rchan arr byte, replies rchan Reply, proceed rchan int, ack wchan int, first bool, reply wchan Reply = {
  try send ack 1
  var input = try recv grants
  assert try recv proceed == 1
  if first then assert std.mailbox.prefetch input 16
  let control, ready = channel int
  let task = spawn coro release control reply
  select {
    recv replies _ => panic "unexpected early reply"
    recv ready n => assert try n == 1
  }
  assert await task
  try send ack 2
  assert try recv proceed == 2
  if !first then assert std.mailbox.prefetch input 16
  var got = try recv replies
  assert got.value == 42
  if let mem = got.memory then assert memsize mem == 4096 else panic "missing reply grant"
  for i in 0..16 {
    let packet = try recv input
    assert packet.len == 4000 && int packet[0] == i
  }
  try send ack 3
}

fn exercise first bool = {
  let tx, rx = channel arr byte 1
  let grant, grants = channel rchan arr byte 1
  let reply, replies = channel Reply
  let notify, proceed = channel int 1
  let ack, progress = channel int 1
  let _ = try spawn cell peer grants replies proceed ack first reply
  assert try recv progress == 1
  try send grant rx
  try send notify 1
  assert try recv progress == 2
  try send notify 2
  var bytes = arr 4000 byte
  for i in 0..16 {
    bytes[0] = byte i
    try send tx (copy bytes[0..4000])
  }
  assert try recv progress == 3
}

fn send_window out wchan arr byte, next wchan arr byte = {
  for _ in 0..16 { try send out (copy "a") }
  try send next (copy "b")
}

-- A reader clone retains its window. Once the last reader drops, the
-- other channel can use it even while the first writer is still live.
fn release_window = {
  let out, a = channel arr byte 1
  let next, b = channel arr byte 1
  var first = a
  var second = b
  let _ = try spawn cell send_window (clone out) next
  assert std.mailbox.prefetch first 16
  for _ in 0..16 { assert (try recv first)[0] == 97 }
  let held = clone first
  drop first
  assert !std.mailbox.prefetch second 16
  drop held
  assert std.mailbox.prefetch second 16
  assert (try recv second)[0] == 98
  drop out
}

fn main = {
  exercise true
  exercise false
  release_window ()
  print "mail_prefetch: maximum byte window and queued reply with Memory, in both orders\n"
}
