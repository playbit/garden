-- Owner-side negatives including a saved ciphertext from an earlier sign-in.
-- Boot on a fresh test store. All secrets and identities are disposable.
fn main = {
  use sys.vault.tier
  vault.enroll 0 "gardenap" true
  vault.enroll 1 "example" false
  sys.vault.unlock (vault.devicesecret 5)
  let keyname = std.account.keyname 1
  let seed = vault.accountkey ()
  var identity = arr 20 byte
  identity[0] = 1
  identity[1] = 1
  identity[2] = 71
  firstcut identity
  assert vault.status 1 std.vault.PutAccount "item" "private" == std.vault.Locked
  var marked = try std.vault.request std.vault.KeepAccount "key" (vault.devicesecret 7)
  marked.purpose = std.vault.Signs
  assert (sys.vault.serve sys.vault.compartments[1] marked).status == std.vault.Locked
  assert vault.keep 0 keyname seed std.vault.Derives == std.vault.Ok
  assert vault.status 0 std.vault.Confirm keyname identity == std.vault.Absent
  assert vault.status 0 std.vault.Forget keyname "" == std.vault.Ok
  assert sys.vault.deposit keyname seed == std.vault.Ok
  assert vault.status 1 std.vault.Confirm keyname identity == std.vault.Invalid
  assert vault.status 0 std.vault.Confirm keyname identity == std.vault.Ok
  assert vault.status 0 std.vault.PutAccount "item" "private" == std.vault.Invalid
  assert (sys.vault.serve sys.vault.compartments[0] marked).status == std.vault.Invalid
  assert vault.status 1 std.vault.PutAccount "item" "private" == std.vault.Ok
  let local = vault.ask 1 std.vault.Get "item" ""
  assert local.status == std.vault.Ok && sys.vault.same local.data "private"
  var c = tier.compartment "example"
  var row = sys.vault.Row { }
  assert tier.fetch c "item" row == std.vault.Ok
  var out = arr 16 byte
  assert sys.vault.unseal c row out[0..16]
  var expand = try std.vault.request std.vault.Expand keyname sys.vault.TIER_SALT
  expand.purpose = std.vault.Derives
  push expand.to 97
  assert (sys.vault.serve sys.vault.compartments[0] expand).status == std.vault.Invalid
  push expand.data 0
  assert (sys.vault.serve sys.vault.compartments[0] expand).status == std.vault.Invalid
  let derived = vault.ask 0 std.vault.Derive keyname sys.vault.TIER_SALT
  assert derived.status == std.vault.Ok
  let original = tier.key
  for i in 0..32 { tier.key[i] = derived.data[i] }
  c = tier.compartment "example"
  assert !sys.vault.unseal c row out[0..16]
  tier.key = original
  availability ()
  let id = tier.locator.logical
  var physical = tier.locator.physical
  assert vault.status 0 std.vault.SignOut "" "" == std.vault.Ok
  assert tier.locator.phase == 0 && !tier.active && sys.vault.same tier.key (arr 32 byte)
  assert std.replica.open id physical[0..16] false < 0
  assert vault.status 0 std.vault.Derive keyname sys.vault.TIER_SALT == std.vault.Absent
  assert vault.status 1 std.vault.Get "item" "" == std.vault.Absent
  c = tier.compartment "example"
  assert !sys.vault.unseal c row out[0..16]
  identity[2] = 72
  assert sys.vault.deposit keyname (vault.devicesecret 9)[0..16] == std.vault.Ok
  assert vault.status 0 std.vault.Confirm keyname identity == std.vault.Ok
  c = tier.compartment "example"
  assert !sys.vault.unseal c row out[0..16]
  pendingreplacement identity
  print "vault tier: provenance, compartment, salt, retirement and other-account ciphertext passed\n"
}

-- Hold a different private tree open to make the saved selection busy.
-- Once that temporary Space retires, a normal Get must reopen the original.
fn availability = {
  use sys.vault.tier
  let saved = tier.locator
  var temp = arr 16 byte
  assert vault.status 1 std.vault.Put "local" "kept" == std.vault.Ok
  assert vault.status 0 std.vault.ForgetUnused (std.account.keyname 1) "" == std.vault.Exists
  assert vault.status 1 std.vault.ForgetUnused (std.account.keyname 1) "" == std.vault.Invalid
  -- Close the live mapping. The all-zero ID names no disk Space.
  tier.clear ()
  assert std.replica.retire temp == 0
  assert std.replica.open saved.logical temp[0..16] true == 0
  assert vault.status 1 std.vault.Get "item" "" == std.vault.Full
  assert vault.status 1 std.vault.Forget "item" "" == std.vault.Full
  assert vault.status 1 std.vault.PutAccount "other" "" == std.vault.Full
  assert vault.status 1 std.vault.Get "local" "" == std.vault.Ok
  assert std.replica.retire temp == 0
  tier.locator.physical = temp
  assert vault.status 1 std.vault.Get "item" "" == std.vault.Damaged
  tier.locator = saved
  let reopened = vault.ask 1 std.vault.Get "item" ""
  assert reopened.status == std.vault.Ok && sys.vault.same reopened.data "private"
}

-- Resume at the persisted replacement intent. The first request after it
-- is a late cleanup from the AP attempt, before AP knows the current slot.
fn pendingreplacement identity arr 20 byte = {
  use sys.vault
  let old = ref vault.compartments[0]
  var next = identity
  next[1] = 2
  next[2] = 73
  let key = std.account.keyname 2
  assert vault.deposit key (tests.vault.accountkey ()) == std.vault.Ok
  var replacement = vault.Row { used = true, kind = vault.DATA, owner = old.owner, name = vault.nametag old "identity" }
  vault.seal old replacement next
  vault.retirement = vault.Retirement { true, 2, old.label, replacement }
  commit vault.retirement
  assert tests.vault.status 0 std.vault.ForgetUnused key "" == std.vault.Exists
  let saved = tests.vault.ask 0 std.vault.Get "identity" ""
  assert saved.status == std.vault.Ok && vault.same next saved.data
  assert tests.vault.status 0 std.vault.Derive key "proof" == std.vault.Ok
  assert tests.vault.status 1 std.vault.PutAccount "new account" "ok" == std.vault.Ok
}

-- The first confirmation journal is on disk, but the identity row and
-- locator have yet to be installed. Only the ordinary grant is live at
-- unlock. Its first marked write needs the recovered tier immediately.
fn firstcut identity arr 20 byte = {
  use sys.vault
  let c = ref vault.compartments[0]
  let name = std.account.keyname 1
  assert vault.deposit name (tests.vault.accountkey ()) == std.vault.Ok
  var row = vault.Row { used = true, kind = vault.DATA, owner = c.owner, name = vault.nametag c "identity" }
  vault.seal c row identity
  vault.retirement = vault.Retirement { true, 0, c.label, row }
  commit vault.retirement
  c.live = false
  vault.opened ()
  assert tests.vault.status 1 std.vault.PutAccount "after cut" "ok" == std.vault.Ok
  c.live = true
  assert tests.vault.status 0 std.vault.SignOut "" "" == std.vault.Ok
}
