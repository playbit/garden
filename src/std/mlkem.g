-- FIPS 203, ML-KEM-768. Only the public matrix seed affects rejection sampling.
const Q u32 = 3329

type Poly = arr 256 u32

type Private = rec
  s arr 3 Poly,
  t arr 3 Poly,
  rho arr 32 byte,
  hash arr 32 byte,
  z arr 32 byte

-- Every dividend is at most 2*q*q+q. Multiplication by ceil(2^40/q)
-- approximates division with error < 1/q on this range, giving the exact
-- floor even at a multiple of q. Avoid a division with a secret dividend.
fn quotient x u32 -> u32 = u32 (u64 x * 330282857 >> 40)

fn reduce x u32 -> u32 = x - Q * quotient x

-- Appendix A. Table i is 17^BitRev7(i) in the field.
fn roots -> arr 128 u32 = {
  var result = arr 128 u32
  var power = u32 1
  for i in 0..128 {
    var v = i
    var reverse = 0
    for _ in 0..7 {
      reverse = reverse * 2 + v % 2
      v = v / 2
    }
    result[reverse] = power
    power = reduce (power * 17)
  }
  result
}

global zeta arr 128 u32 = roots ()

-- Algorithms 9 and 10. All indices and twiddle factors are public.
fn ntt a view u32 = {
  var width = 128
  var root = 1
  while width >= 2 {
    var start = 0
    while start < 256 {
      let factor = zeta[root]
      root = root + 1
      for j in start..start + width {
        let x = a[j]
        let y = reduce (factor * a[j + width])
        a[j] = reduce (x + y)
        a[j + width] = reduce (x + Q - y)
      }
      start = start + 2 * width
    }
    width = width / 2
  }
}

fn inverse a view u32 = {
  var width = 2
  var root = 127
  while width <= 128 {
    var start = 0
    while start < 256 {
      let factor = zeta[root]
      root = root - 1
      for j in start..start + width {
        let x = a[j]
        let y = a[j + width]
        a[j] = reduce (x + y)
        a[j + width] = reduce (factor * (y + Q - x))
      }
      start = start + 2 * width
    }
    width = width * 2
  }
  for i in 0..256 { a[i] = reduce (a[i] * 3303) }
}

-- Algorithms 11 and 12. Accumulate one product in the NTT domain.
fn product sum view u32, a slice u32, b slice u32 = {
  for pair in 0..128 {
    let i = 2 * pair
    let root = zeta[64 + pair / 2]
    let gamma = if pair % 2 == 0 then root else Q - root
    let high = reduce (a[i + 1] * b[i + 1])
    sum[i] = reduce (sum[i] + a[i] * b[i] + gamma * high)
    sum[i + 1] = reduce (sum[i + 1] + a[i] * b[i + 1] + a[i + 1] * b[i])
  }
}

-- Algorithm 7. One SHAKE128 block contains 56 pairs of 12-bit candidates.
fn matrix rho str, col int, row int -> Poly = {
  var input = arr 34 byte
  for i in 0..32 { input[i] = rho[i] }
  input[32] = byte col
  input[33] = byte row
  var xof = keccak.shake128 input
  var p = arr 256 u32
  var count = 0
  while count < 256 {
    var stream = arr 168 byte
    keccak.squeeze xof stream
    for j in 0..56 {
      let lo = u32 stream[3 * j] | (u32 stream[3 * j + 1] & 15) << 8
      let hi = u32 stream[3 * j + 1] >> 4 | u32 stream[3 * j + 2] << 4
      if lo < Q then {
        p[count] = lo
        count = count + 1
        if count == 256 then return p
      }
      if hi < Q then {
        p[count] = hi
        count = count + 1
        if count == 256 then return p
      }
    }
  }
  p
}

-- Algorithm 8. Both noise parameters are 2 for ML-KEM-768.
fn noise seed str, nonce int -> Poly = {
  var input = arr 33 byte
  for i in 0..32 { input[i] = seed[i] }
  input[32] = byte nonce
  var stream = arr 128 byte
  keccak.shake256 input stream
  var out = arr 256 u32
  for i in 0..256 {
    let v = u32 stream[i / 2] >> u32 (4 * (i % 2))
    let a = (v & 1) + (v >> 1 & 1)
    let b = (v >> 2 & 1) + (v >> 3 & 1)
    out[i] = reduce (Q + a - b)
  }
  out
}

-- Section 4.2.1. Pack canonical coefficients for width 12; compress
-- ciphertext coefficients and message bits before packing other widths.
fn encode p slice u32, width int, out view byte = {
  let bitscale = u32 1 << u32 width
  var bits = 0
  var acc = u32 0
  var pos = 0
  for i in 0..256 {
    let v = if width == 12 then p[i] else quotient (p[i] * bitscale + 1664) & bitscale - 1
    acc = acc | v << u32 bits
    bits = bits + width
    while bits >= 8 {
      out[pos] = byte (acc & 255)
      pos = pos + 1
      acc = acc >> 8
      bits = bits - 8
    }
  }
}

-- Decode and decompress the 1-, 4- or 10-bit input coefficients.
fn decode input str, width int -> Poly = {
  let bitscale = u32 1 << u32 width
  var out = arr 256 u32
  var bits = 0
  var acc = u32 0
  var pos = 0
  for i in 0..256 {
    while bits < width {
      acc = acc | u32 input[pos] << u32 bits
      bits = bits + 8
      pos = pos + 1
    }
    out[i] = (acc & bitscale - 1) * Q + bitscale / 2 >> u32 width
    acc = acc >> u32 width
    bits = bits - width
  }
  out
}

-- Algorithms 13 and 16. The caller supplies independent random d and z.
scrub fn generate seed str, out ref Private, publickey view byte -> bool = {
  if seed.len != 64 || publickey.len != 1184 then return false
  var input = arr 33 byte
  for i in 0..32 { input[i] = seed[i] }
  input[32] = 3
  let expanded = keccak.sha3_512 input
  for i in 0..32 {
    out.rho[i] = expanded[i]
    out.z[i] = seed[32 + i]
    publickey[1152 + i] = expanded[i]
  }
  for i in 0..3 {
    out.s[i] = noise expanded[32..64] i
    ntt out.s[i]
  }
  for i in 0..3 {
    out.t[i] = noise expanded[32..64] (3 + i)
    ntt out.t[i]
    for j in 0..3 {
      let a = matrix out.rho j i
      product out.t[i] a out.s[j]
    }
    encode out.t[i] 12 publickey[i * 384..(i + 1) * 384]
  }
  out.hash = keccak.sha3_256 publickey
  true
}

-- Algorithm 14 uses only the recipient public key.
fn pkeencrypt t slice Poly, rho str, message str, coins str, ciphertext view byte = {
  var y = arr 3 Poly
  for i in 0..3 {
    y[i] = noise coins i
    ntt y[i]
  }
  var v = arr 256 u32
  for i in 0..3 {
    var u = arr 256 u32
    for j in 0..3 {
      let a = matrix rho i j
      product u a y[j]
    }
    inverse u
    let e = noise coins (3 + i)
    for j in 0..256 { u[j] = reduce (u[j] + e[j]) }
    encode u 10 ciphertext[i * 320..(i + 1) * 320]
    product v t[i] y[i]
  }
  inverse v
  let e = noise coins 6
  let m = decode message 1
  for i in 0..256 { v[i] = reduce (v[i] + e[i] + m[i]) }
  encode v 4 ciphertext[960..1088]
}

fn encrypt key ref Private, message str, coins str, ciphertext view byte = pkeencrypt key.t key.rho message coins ciphertext

-- Algorithms 17 and 20. Reject noncanonical public coefficients at the
-- encoding boundary (section 7.2). The caller supplies 32 fresh random bytes.
scrub fn encapsulate publickey str, coins str, ciphertext view byte, secret view byte -> bool = {
  if publickey.len != 1184 || coins.len != 32 || ciphertext.len != 1088 || secret.len != 32 then return false
  var t = arr 3 Poly
  for k in 0..3 {
    for i in 0..128 {
      let pos = 384 * k + 3 * i
      let lo = u32 publickey[pos] | (u32 publickey[pos + 1] & 15) << 8
      let hi = u32 publickey[pos + 1] >> 4 | u32 publickey[pos + 2] << 4
      if lo >= Q || hi >= Q then return false
      t[k][2 * i] = lo
      t[k][2 * i + 1] = hi
    }
  }
  var input = arr 64 byte
  let hash = keccak.sha3_256 publickey
  for i in 0..32 {
    input[i] = coins[i]
    input[32 + i] = hash[i]
  }
  let derived = keccak.sha3_512 input
  pkeencrypt t publickey[1152..1184] coins derived[32..64] ciphertext
  for i in 0..32 { secret[i] = derived[i] }
  true
}

-- Algorithms 15 and 18. Every full-length input yields a secret. Select
-- J(z || c) on a mismatch without branching on the result of re-encryption.
scrub fn decapsulate key ref Private, ciphertext str, secret view byte -> bool = {
  if ciphertext.len != 1088 || secret.len != 32 then return false
  var producthat = arr 256 u32
  for i in 0..3 {
    var u = decode ciphertext[i * 320..(i + 1) * 320] 10
    ntt u
    product producthat key.s[i] u
  }
  inverse producthat
  var v = decode ciphertext[960..1088] 4
  for i in 0..256 { v[i] = reduce (v[i] + Q - producthat[i]) }
  var input = arr 64 byte
  encode v 1 input[0..32]
  for i in 0..32 { input[32 + i] = key.hash[i] }
  let candidate = keccak.sha3_512 input
  var check = arr 1088 byte
  encrypt key input[0..32] candidate[32..64] check
  var difference = u32 0
  var rejectinput = arr 1120 byte
  for i in 0..32 { rejectinput[i] = key.z[i] }
  for i in 0..1088 {
    difference = difference | u32 (check[i] ^ ciphertext[i])
    rejectinput[32 + i] = ciphertext[i]
  }
  var rejected = arr 32 byte
  keccak.shake256 rejectinput rejected
  let rejectmask = byte ((difference + 255 >> 8) * 255)
  for i in 0..32 { secret[i] = candidate[i] ^ (candidate[i] ^ rejected[i]) & rejectmask }
  true
}
