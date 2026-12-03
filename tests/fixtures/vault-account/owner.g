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
  print "vault tier: provenance, compartment, salt, retirement and other-account ciphertext passed\n"
}
