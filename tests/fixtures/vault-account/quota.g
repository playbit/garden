-- Three shared 1 KiB values leave each replica room for one offline edit.
fn run op int = {
  use std.vault
  var v = try vault.open ()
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
    let name = if op == 1 then "A edit" else "B edit"
    assert vault.putaccount v name bytes == vault.Ok
    assert vault.put v "local overflow" "x" == vault.Full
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
