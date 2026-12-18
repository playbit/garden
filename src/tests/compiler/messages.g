-- Drive the existing byte-message programs over a real boot channel.
-- Untyped attachments do not belong to arr byte. The receiver retires
-- them, including the writer whose release wakes build_bytes.
type Hello = rec kind u32, n i32, ok bool

fn main port cap Mailbox = {
  let out, inbox = std.mailbox.split arr byte port
  let first = try recv inbox
  if first.len == 4 then {
    assert load u32 first 0 == 0x04030201
    return
  }
  let h = try decode Hello first
  if h.kind == 3 then {
    assert h.ok && h.n == 0
    let second = try decode Hello (try recv inbox)
    assert second.kind == 1 && second.n == 13 && second.ok
  } else assert h.kind == 2 && h.n == -1 && !h.ok
  try send out (encode Hello { 1, 42, true })
  try send out (encode Hello { 1, 7, true })
  try send out (encode Hello { 3, 0, false })
  if let _ = recv inbox then panic "unexpected bytes"
}
