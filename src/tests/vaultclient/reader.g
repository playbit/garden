fn main = {
  if let _ = std.vault.open () then panic "raw child received a vault grant"
  let _, inbox = endpoint int
  assert try recv inbox == 73
  print "vault fixture raw reader kept its channel\n"
}
