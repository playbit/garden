fn main = {
  var v = try std.vault.open ()
  let deadline = monotime () + 30sec
  while monotime () < deadline {
    let status, value = std.vault.get v "conflict"
    if status == std.vault.Ok && std.ap.equal value "offline B" then {
      print "tier fixture read the later offline edit\n"
      return
    }
    yield ()
  }
  assert false
}
