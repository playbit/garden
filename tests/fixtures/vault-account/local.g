fn main startup std.start.Grants = {
  var grants = startup
  var v = try std.vault.open (ref grants)
  let status, value = std.vault.get v "local name"
  assert status == std.vault.Ok && std.ap.equal value "local plaintext sentinel"
  assert std.vault.putaccount v "signed out" "x" == std.vault.Locked
  print "tier fixture retained the local-only value\n"
}
