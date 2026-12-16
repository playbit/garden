-- The harness supplies an actual encoded leaf observed on the Alice link.
fn check -> int = {
  use sys.vault
  while !vault.tier.active { yield () }
  let captured = witness ()
  var bytes = arr 256 byte
  tests.vault.unhex captured bytes[0..256]
  let n = captured.len / 2
  assert n >= 98 && n <= 256
  var row = vault.Row { kind = bytes[48], purpose = bytes[49], size = u32 (n - 98) }
  for i in 0..32 {
    row.name[i] = bytes[16 + i]
    row.salt[i] = bytes[50 + i]
  }
  for i in 0..n - 82 { row.sealed[i] = bytes[82 + i] }
  var c = vault.tier.compartment "tier-test-client"
  var output = arr 256 byte
  assert !vault.unseal c row output[0..256]
  print "tier fixture Bob refused Alice's captured row\n"
  0
}

fn main boot rchan sys.vault.Grant = {
  let _ = spawn coro check ()
  sys.vault.main boot
}
