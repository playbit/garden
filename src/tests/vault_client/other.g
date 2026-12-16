-- A receive-only channel can carry an ordinary program protocol. The
-- child reads its own typed message after the parent opens its grants.
fn main startup std.start.Grants = {
  var grants = startup
  if let _ = std.clipboard.open (ref grants) then print "vault fixture opened clipboard first\n"
  exercise (ref grants) 2
  let tx, rx = channel int
  let _ = try spawn prog reader.main rx
  try send tx 73
  assert !send tx 0
}
