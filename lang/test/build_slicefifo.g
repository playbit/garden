-- expect: ok
-- run: slicefifo: both unread records survived wraparound
type Text = rec text str
fn main = {
  let tx, rx = channel Text 17
  var bytes = arr 1512 byte
  let a = Text { text = bytes[0..1000] }
  for _ in 0..15 { try send tx a }
  bytes[0] = 123
  try send tx Text { text = bytes }
  for _ in 0..15 {
    let first = try recv rx
    assert first.text.len == 1000 && first.text[0] == 0
  }
  for _ in 0..15 { try send tx a }
  -- Local queues deeper than SYS_CHANNEL_DEPTH have 1024 bytes per slot.
  -- Fifteen 1024-byte entries end at the head. One slot is unused,
  -- but the write would overlap the second record.
  select {
    send tx Text { text = bytes[0..232] } _ => panic "overwrote an unread record"
    default => { }
  }
  let second = try recv rx
  assert second.text.len == 1512 && second.text[0] == 123
  for _ in 0..15 {
    let third = try recv rx
    assert third.text.len == 1000 && third.text[0] == 0
  }
  -- A transferable queue always reserves room for a full message.
  let send3, recv3 = channel Text 3
  for _ in 0..3 { try send send3 Text { text = bytes } }
  for _ in 0..3 {
    let item = try recv recv3
    assert item.text.len == 1512 && item.text[0] == 123
  }
  print "slicefifo: both unread records survived wraparound\n"
}
