fn main startup std.start.Grants = {
  var grants = startup
  var v = try std.vault.open (ref grants)
  let absent, _ = std.vault.get v "marked name"
  let signed, _ = std.vault.sign v "marked signing key" "vault sync challenge"
  assert absent == std.vault.Absent && !signed
  print "tier fixture cannot read the earlier account\n"
}
