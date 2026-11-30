-- SEC 1 uncompressed P-256 point encoding and RFC 8446 section 4.2.8.2.
-- Private-scalar arithmetic uses fixed operation counts and limb accesses.
-- The mixed Jacobian addition selects its exceptional cases by bit mask.
fn valid secret str -> bool = {
  if secret.len != 32 then return false
  let k = p256.frombytes secret
  let order = p256.order ()
  let _, less = p256.difference k order.p
  less & p256.nonzero k != 0
}

fn encoded x p256.Num, dest view byte = {
  assert dest.len == 32
  for i in 0..32 { dest[31 - i] = byte (x.d[i / 4] >> u32 (i % 4 * 8) & 255) }
}

fn multiply secret str, b p256.Affine, m ref p256.Mod -> arr 65 byte = {
  let one = p256.mult (p256.one ()) m.rr m
  var q = p256.Point { }
  for i in 0..256 {
    let doubled = p256.twice q m
    let sum = p256.add doubled b one m
    let bit = u32 (secret[i / 8] >> byte (7 - i % 8) & 1)
    q = p256.selectpoint doubled sum bit
  }
  let inv = p256.inverse q.z m
  let zz = p256.mult inv inv m
  let x = p256.mult (p256.mult q.x zz m) (p256.one ()) m
  let y = p256.mult (p256.mult q.y (p256.mult zz inv m) m) (p256.one ()) m
  var result = arr 65 byte
  result[0] = 4
  encoded x result[1..33]
  encoded y result[33..65]
  result
}

fn share secret str -> opt arr 65 byte = {
  if !valid secret then return None
  var f = p256.field ()
  let base = p256.Affine { x = p256.gx (), y = p256.gy () }
  Some (multiply secret base f)
}

-- P-256 has cofactor one. A finite affine point on the curve has
-- the prime subgroup order, so a valid scalar gives a finite result.
fn agree secret str, peer str, result view byte -> bool = {
  if result.len != 32 || !valid secret then return false
  var f = p256.field ()
  if let b = p256.decodepoint peer f then {
    let out = multiply secret b f
    for i in 0..32 { result[i] = out[1 + i] }
    return true
  }
  false
}
