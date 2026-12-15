-- A receive-only channel can carry an ordinary program protocol. The
-- child probes for a grant and then reads its own typed message.
fn main = {
  if let _ = std.clipboard.open () then print "vault fixture opened clipboard first\n"
  exercise 2
  let tx, rx = channel int
  let _ = try spawn prog reader.main rx
  try send tx 73
  assert !send tx 0
}
