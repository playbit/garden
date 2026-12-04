fn main = {
  var v = try std.vault.open ()
  let absent, _ = std.vault.get v "marked name"
  let signed, _ = std.vault.sign v "marked signing key" "vault sync challenge"
  assert absent == std.vault.Absent && !signed
  print "tier fixture cannot read the earlier account\n"
}
