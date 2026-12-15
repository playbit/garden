-- A fills its last KiB locally and B fills it with a marked row. Freeing
-- the local item increases capacity without changing the selected KVT.
fn run startup std.start.Grants, op int = {
  use std.vault
  var grants = startup
  var v = try vault.open (ref grants)
  var bytes = arr 1024 byte
  bytes[0] = 93
  if op == 0 then {
    for name in "abc" {
      var key = arr 1 byte
      key[0] = name
      assert vault.putaccount v key bytes == vault.Ok
    }
  } else if op == 1 || op == 2 then {
    let original, value = vault.get v "c"
    assert original == vault.Ok && value.len == 1024
    let written = if op == 1 then vault.put v "A edit" bytes else vault.putaccount v "B edit" bytes
    assert written == vault.Ok
    assert vault.put v "local overflow" "x" == vault.Full
  } else if op == 6 then {
    assert vault.put v "a" "shadow" == vault.Exists
    assert vault.put v "too many bytes" "x" == vault.Full
    assert vault.put v "A edit" "smaller" == vault.Ok
    assert vault.put v "A edit" bytes == vault.Ok
  } else if op == 3 then {
    let absent, _ = vault.get v "B edit"
    assert absent == vault.Absent
    assert vault.forget v "A edit" == vault.Ok
  } else if op == 5 then {
    let deadline = monotime () + 20sec
    var ready = false
    while !ready && monotime () < deadline {
      let result, value = vault.get v "c"
      ready = result == vault.Ok && std.ap.equal bytes value
      if !ready then yield ()
    }
    assert ready
  } else {
    let deadline = monotime () + 20sec
    while monotime () < deadline {
      let result, value = vault.get v "B edit"
      let removed, _ = vault.get v "A edit"
      if result == vault.Ok && std.ap.equal bytes value && removed == vault.Absent then break
      yield ()
    }
    let result, value = vault.get v "B edit"
    let removed, _ = vault.get v "A edit"
    assert result == vault.Ok && std.ap.equal bytes value && removed == vault.Absent
  }
  print "tier fixture quota assertion passed\n"
}
