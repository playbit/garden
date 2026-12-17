-- run: main:4 message larger than SYS_MSG_MAX
-- run: (a fault record)
type Note = rec text str
fn main = {
  let bytes = arr 3985 byte
  let exact = encode (Note { bytes[0..3984] })
  assert exact.len == 4000
  let _ = encode (Note { bytes[0..3985] })
}
