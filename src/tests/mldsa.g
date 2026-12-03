-- OpenSSL 3.6.4 ML-DSA-65, seed = 00..1f, test-entropy = 80..9f.
-- Compare SHA3-256 of the full raw public key and signature. OpenSSL's
-- pkeyutl used the external context and raw message below.
-- Add a duplicate first hint and adjust row ends. A lax decoder would
-- reconstruct exactly the valid hint polynomial from this signature.
-- z[0] = gamma1: the packed representative of an out-of-norm response is 0.
-- A second independently supplied randomizer changes the signature.
fn main = {
  use std.mldsa std.keccak
  var seed = arr 32 byte
  var randomness = arr 32 byte
  for i in 0..32 {
    seed[i] = byte i
    randomness[i] = byte (128 + i)
  }
  let owner = "Garden fs owner v1"
  let message = "an independent message"
  var pk = arr 1952 byte
  var sig = arr 3309 byte
  assert mldsa.publickey seed pk
  assert hex (keccak.sha3_256 pk) "1800725067e388d837d911fe4f66101cc1961b1bb755030dc574272cfb00013f"
  assert mldsa.sign seed owner message randomness sig
  assert hex (keccak.sha3_256 sig) "e633344bd986825f6cc07d104774b2ab5f1f3e0c1928499cb56bcf9c41ddd862"
  assert mldsa.verify pk owner message sig
  assert !mldsa.verify pk "Garden fs writer v1" message sig
  assert !mldsa.verify pk owner "a changed message" sig
  assert !mldsa.verify pk[1..1952] owner message sig
  assert !mldsa.verify pk owner message sig[0..3308]
  pk[32] = pk[32] ^ 1
  assert !mldsa.verify pk owner message sig
  pk[32] = pk[32] ^ 1
  var longcontext = arr 256 byte
  assert !mldsa.verify pk longcontext message sig
  assert !mldsa.sign seed longcontext message randomness sig
  assert !mldsa.sign seed owner message randomness[0..31] sig
  assert !mldsa.sign seed owner message randomness sig[0..3308]
  assert !mldsa.publickey seed[1..32] pk
  assert !mldsa.publickey seed pk[0..1951]
  assert mldsa.verify pk owner message sig
  var corrupt = sig
  let used = int sig[3308]
  assert used < 55 && sig[3303] > 0
  for i in 0..used { corrupt[3248 + i + 1] = sig[3248 + i] }
  for i in 0..6 { corrupt[3303 + i] = sig[3303 + i] + 1 }
  assert !mldsa.verify pk owner message corrupt
  corrupt = sig
  corrupt[3248 + used] = 1
  assert !mldsa.verify pk owner message corrupt
  corrupt = sig
  corrupt[3304] = sig[3303] - 1
  assert !mldsa.verify pk owner message corrupt
  corrupt = sig
  corrupt[3308] = 56
  assert !mldsa.verify pk owner message corrupt
  corrupt = sig
  corrupt[48] = 0
  corrupt[49] = 0
  corrupt[50] = corrupt[50] & 240
  assert !mldsa.verify pk owner message corrupt
  randomness[0] = randomness[0] ^ 1
  assert mldsa.sign seed owner message randomness corrupt
  assert !hex (keccak.sha3_256 corrupt) "e633344bd986825f6cc07d104774b2ab5f1f3e0c1928499cb56bcf9c41ddd862"
  assert mldsa.verify pk owner message corrupt
  print "ML-DSA-65 OpenSSL key, signature, context and canonical encodings passed\n"
}

fn hex value str, expected str -> bool = {
  if value.len * 2 != expected.len then return false
  let digits = "0123456789abcdef"
  for i in 0..value.len {
    if digits[int value[i] / 16] != expected[2 * i] || digits[int value[i] % 16] != expected[2 * i + 1] then return false
  }
  true
}
