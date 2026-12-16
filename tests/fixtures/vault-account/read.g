fn main startup std.start.Grants = {
  use std.vault
  var grants = startup
  var v = try vault.open (ref grants)
  let deadline = monotime () + 30sec
  while monotime () < deadline {
    let status, value = vault.get v "marked name"
    let ok, signature = vault.sign v "marked signing key" "vault sync challenge"
    if status == vault.Ok && ok then {
      assert std.ap.equal value "synced plaintext sentinel"
      var public = arr 32 byte
      tests.vault.unhex "79b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664" public[0..32]
      assert std.quic.ed25519.verify public "vault sync challenge" signature
      let local, _ = vault.get v "local name"
      assert local == vault.Absent
      print "tier fixture read and verified remote signature\n"
      return
    }
    yield ()
  }
  assert false
}
