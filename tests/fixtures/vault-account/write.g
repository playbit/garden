-- Ordinary clients A and B use the same program label in separate guests.
fn main startup std.start.Grants = {
  use std.vault
  var grants = startup
  var v = try vault.open (ref grants)
  assert vault.put v "local name" "local plaintext sentinel" == vault.Ok
  assert vault.putaccount v "marked name" "synced plaintext sentinel" == vault.Ok
  var seed = arr 32 byte
  for i in 0..32 { seed[i] = byte (i + 1) }
  assert vault.keepaccount v "marked signing key" seed vault.Signs == vault.Ok
  print "tier fixture wrote marked data and key\n"
}
