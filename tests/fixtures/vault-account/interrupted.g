-- Four boots of one disk. The harness stops the cell immediately after
-- the identity commit on boot one and the retiring locator on boot three.
global cutting bool = false

fn main = {
  use sys.vault
  let first = vault.kept.version == 0
  let resetting = vault.kept.version == vault.RESETTING
  tests.vault.enroll 1 "example" false
  if first then {
    tests.vault.enroll 0 "gardenap" true
    vault.unlock (tests.vault.devicesecret 5)
    -- A pre-tier identity with a client-kept derive key in slot one.
    let seed = tests.vault.accountkey ()
    var identity = arr 20 byte
    identity[0] = 1
    identity[1] = 1
    identity[2] = 71
    assert tests.vault.keep 0 (std.account.keyname 1) seed std.vault.Derives == std.vault.Ok
    assert tests.vault.status 0 std.vault.Put "identity" identity == std.vault.Ok
    assert vault.tier.locator.phase == 0
    let name = std.account.keyname 2
    assert vault.deposit name seed == std.vault.Ok
    identity[1] = 2
    cutting = true
    let _ = tests.vault.status 0 std.vault.Confirm name identity
    panic "missed the identity commit\n"
  }
  if resetting then {
    assert vault.tier.locator.phase == vault.tier.RETIRING
    vault.unlock (tests.vault.devicesecret 5)
    assert vault.state == vault.Shut
    vault.unlock (tests.vault.devicesecret 6)
    assert vault.state == vault.Open && vault.kept.version == vault.VERSION
    assert vault.tier.locator.phase == 0 && !vault.retirement.pending
    assert tests.vault.status 1 std.vault.Get "local" "" == std.vault.Absent
    assert tests.vault.status 1 std.vault.PutAccount "marker" "new" == std.vault.Locked
    assert tests.vault.status 1 std.vault.Put "local" "new" == std.vault.Ok
    print "authorized reset finished on reopen\n"
  } else if vault.retirement.pending then {
    vault.unlock (tests.vault.devicesecret 5)
    assert vault.tier.active && vault.tier.slot == 2
    assert tests.vault.status 1 std.vault.PutAccount "marker" "original" == std.vault.Ok
    assert tests.vault.status 1 std.vault.Put "local" "original" == std.vault.Ok
    print "migrated account writable on vault-only reopen\n"
  } else {
    vault.unlock (tests.vault.devicesecret 6)
    assert vault.state == vault.Shut
    cutting = true
    var reset = std.vault.Request { op = std.vault.Reset }
    let _ = vault.govern reset
    panic "missed the retiring commit\n"
  }
}
