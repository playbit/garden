-- expect: ok
-- run: slicefifo: both unread records survived wraparound
type Text = rec text str
fn main = {
  let tx, rx = channel Text 3
  var bytes = arr 1512 byte
  let a = Text { text = bytes[0..1000] }
  try send tx a
  bytes[0] = 123
  try send tx Text { text = bytes }
  let first = try recv rx
  assert first.text.len == 1000
  try send tx a
  -- The wrapped entry ends at the head. One of three slots is unused,
  -- but the write would overlap the second record.
  select {
    send tx Text { text = bytes[0..232] } _ => panic "overwrote an unread record"
    default => { }
  }
  let second = try recv rx
  let third = try recv rx
  assert second.text.len == 1512 && second.text[0] == 123
  assert third.text.len == 1000 && third.text[0] == 0
  print "slicefifo: both unread records survived wraparound\n"
}
