fn main startup std.start.Grants = {
  use std.vault
  var grants = startup
  var v = try vault.open (ref grants)
  let status, _ = vault.get v "local name"
  assert status == vault.Ok || status == vault.Absent
  let edit = if status == vault.Ok then "offline A" else "offline B"
  assert vault.putaccount v "conflict" edit == vault.Ok
  let stored, value = vault.get v "conflict"
  assert stored == vault.Ok && std.ap.equal value edit
  print "tier fixture committed offline edit\n"
}
