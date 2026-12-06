fn clipboard -> int = {
  if let _ = std.clipboard.open () then print "vault fixture also has clipboard\n"
  0
}

-- A receive-only channel can carry an ordinary program protocol. The
-- child probes for a grant and then reads its own typed message.
fn main = {
  let opened = spawn coro clipboard ()
  exercise 2
  let _ = await opened
  let tx, rx = channel int
  let _ = try spawn prog reader.main rx
  try send tx 73
  assert !send tx 0
}
