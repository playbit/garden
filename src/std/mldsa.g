-- FIPS 204, pure ML-DSA-65. Polynomials have 256 coefficients modulo Q.
-- Keep long-lived secret keys as generation seeds (section 3.6.3).
const Q u32 = 8380417

const Gamma1 u32 = 524288
const Gamma2 u32 = 261888
const Beta u32 = 196
const SeedBytes int = 32
const PublicBytes int = 1952
const SignatureBytes int = 3309

type Poly = arr 256 u32
type Short = arr 5 Poly
type Long = arr 6 Poly

type Expanded = rec
  matrix arr 6 Short,
  s1 Short,
  s2 Long,
  t0 Long,
  key arr 32 byte

-- x < 2q. The high bit of the biased difference selects reduction without
-- secret branches. Multiplication folds at bit 23 using 2^23 = 8191 mod q.
fn reduce x u32 -> u32 = x - Q * (x + 16777216 - Q >> 24)

fn mul a u32, b u32 -> u32 = {
  var x = u64 a * u64 b
  for _ in 0..3 { x = (x & 8388607) + (x >> 23) * 8191 }
  reduce (u32 x)
}

fn add a u32, b u32 -> u32 = reduce (a + b)
fn sub a u32, b u32 -> u32 = reduce (a + Q - b)

-- Whether the centered representative has magnitude at least bound.
fn exceeds x u32, bound u32 -> u32 = x + 16777216 - bound >> 24 & 16777216 + Q - bound - x >> 24

-- FIPS 204 algorithms 41 and 42. All stages, twiddles and indices are public.
fn roots -> arr 256 u32 = {
  var result = arr 256 u32
  var power = u32 1
  for i in 0..256 {
    var index = 0
    var v = i
    for _ in 0..8 {
      index = 2 * index + v % 2
      v = v / 2
    }
    result[index] = power
    power = mul power 1753
  }
  result
}

global twiddle arr 256 u32 = roots ()

fn ntt a view u32 = {
  var width = 128
  var root = 1
  while width > 0 {
    var start = 0
    while start < 256 {
      let factor = twiddle[root]
      root = root + 1
      for i in start..start + width {
        let x = a[i]
        let y = mul factor a[i + width]
        a[i] = add x y
        a[i + width] = sub x y
      }
      start = start + width * 2
    }
    width = width / 2
  }
}

fn inverse a view u32 = {
  var width = 1
  var root = 255
  while width < 256 {
    var start = 0
    while start < 256 {
      let factor = Q - twiddle[root]
      root = root - 1
      for i in start..start + width {
        let x = a[i]
        let y = a[i + width]
        a[i] = add x y
        a[i + width] = mul factor (sub x y)
      }
      start = start + 2 * width
    }
    width = width * 2
  }
  for i in 0..256 { a[i] = mul a[i] 8347681 }
}

fn rowproduct row slice Poly, vector slice Poly -> Poly = {
  var out = arr 256 u32
  for j in 0..5 { for i in 0..256 { out[i] = add out[i] (mul row[j][i] vector[j][i]) } }
  out
}

fn product a slice u32, b slice u32 -> Poly = {
  var out = arr 256 u32
  for i in 0..256 { out[i] = mul a[i] b[i] }
  inverse out
  out
}

-- Algorithm 30. Only the public matrix seed controls rejection.
fn matrixpoly rho str, col int, row int -> Poly = {
  var seed = arr 34 byte
  for i in 0..32 { seed[i] = rho[i] }
  seed[32] = byte col
  seed[33] = byte row
  var stream = keccak.shake128 seed
  var out = arr 256 u32
  var count = 0
  while count < 256 {
    var block = arr 168 byte
    keccak.squeeze stream block
    for i in 0..56 {
      let n = u32 block[3 * i] | u32 block[3 * i + 1] << 8 | u32 (block[3 * i + 2] & 127) << 16
      if n < Q then {
        out[count] = n
        count = count + 1
        if count == 256 then return out
      }
    }
  }
  out
}

fn freshstream seed str, nonce int -> keccak.State = {
  var input = arr 66 byte
  for i in 0..64 { input[i] = seed[i] }
  input[64] = byte (nonce % 256)
  input[65] = byte (nonce / 256)
  keccak.absorb input 136 0x1f
}

-- Algorithm 31: select the first 256 nibbles below 9. A fixed bitonic
-- sorting network orders acceptable samples by their original index without
-- revealing the secret sampling pattern. Read 512 bytes (Appendix C: >=481).
fn noise seed str, nonce int, out view u32 -> bool = {
  var stream = freshstream seed nonce
  var block = arr 512 byte
  keccak.squeeze stream block
  var samples = arr 1024 u32
  for i in 0..1024 {
    let n = u32 block[i / 2] >> u32 (4 * (i % 2)) & 15
    samples[i] = n + 7 >> 4 << 15 | u32 i << 4 | n
  }
  var span = 2
  while span <= 1024 {
    var step = span / 2
    while step > 0 {
      for i in 0..1024 {
        let j = int (u32 i ^ u32 step)
        if j > i then {
          let a = samples[i]
          let b = samples[j]
          let reverse = u32 (i / span % 2)
          let swap = 65535 + a - b >> 16 ^ reverse
          let delta = (a ^ b) & swap * 65535
          samples[i] = a ^ delta
          samples[j] = b ^ delta
        }
      }
      step = step / 2
    }
    span = span * 2
  }
  if samples[255] >= 32768 then return false
  for i in 0..256 { out[i] = reduce (Q + 4 - (samples[i] & 15)) }
  true
}

-- Algorithms 16 and 18, with sign and power-of-two rounding at their caller.
fn pack values slice u32, width int, out view byte = {
  var acc = u32 0
  var bits = 0
  var pos = 0
  for v in values {
    acc = acc | v << u32 bits
    bits = bits + width
    while bits >= 8 {
      out[pos] = byte (acc & 255)
      acc = acc >> 8
      bits = bits - 8
      pos = pos + 1
    }
  }
}

fn unpack input str, width int -> Poly = {
  var out = arr 256 u32
  var acc = u32 0
  var bits = 0
  var pos = 0
  let mask = (u32 1 << u32 width) - 1
  for i in 0..256 {
    while bits < width {
      acc = acc | u32 input[pos] << u32 bits
      bits = bits + 8
      pos = pos + 1
    }
    out[i] = acc & mask
    bits = bits - width
    acc = acc >> u32 width
  }
  out
}

-- Algorithm 6. Retain s1, s2 and t0 in the NTT domain for signing.
fn expand seed str, work ref Expanded, pk view byte -> bool = {
  var input = arr 34 byte
  for i in 0..32 { input[i] = seed[i] }
  input[32] = 6
  input[33] = 5
  var expanded = arr 128 byte
  keccak.shake256 input expanded
  for i in 0..32 { work.key[i] = expanded[96 + i] }
  for col in 0..5 {
    if !noise expanded[32..96] col work.s1[col] then return false
    ntt work.s1[col]
  }
  for row in 0..6 {
    for col in 0..5 { work.matrix[row][col] = matrixpoly expanded[0..32] col row }
    if !noise expanded[32..96] (5 + row) work.s2[row] then return false
    var t = rowproduct work.matrix[row] work.s1
    inverse t
    for i in 0..256 {
      let v = add t[i] work.s2[row][i]
      t[i] = v + 4095 >> 13
      work.t0[row][i] = sub v (t[i] << 13)
    }
    pack t 10 pk[32 + row * 320..32 + (row + 1) * 320]
    ntt work.s2[row]
    ntt work.t0[row]
  }
  for i in 0..32 { pk[i] = expanded[i] }
  true
}

scrub fn publickey seed str, out view byte -> bool = {
  if seed.len != SeedBytes || out.len != PublicBytes then return false
  var work = Expanded { }
  expand seed work out
}

-- Algorithms 2 and 3: pure ML-DSA over a byte string with external context.
fn representative pk str, context str, message str -> arr 64 byte = {
  var tr = arr 64 byte
  keccak.shake256 pk tr
  var prefix = arr 2 byte
  prefix[1] = byte context.len
  var state = keccak.State { rate = 136 }
  keccak.absorbbytes state tr
  keccak.absorbbytes state prefix
  keccak.absorbbytes state context
  keccak.absorbbytes state message
  keccak.finish state 0x1f
  var mu = arr 64 byte
  keccak.squeeze state mu
  mu
}

-- Algorithm 29. The challenge hash determines all samples and indices.
fn challenge commitment str -> Poly = {
  var stream = keccak.absorb commitment 136 0x1f
  var signs = arr 8 byte
  keccak.squeeze stream signs
  var out = arr 256 u32
  for i in 207..256 {
    var index = arr 1 byte
    keccak.squeeze stream index
    while int index[0] > i { keccak.squeeze stream index }
    let j = int index[0]
    let bit = u32 signs[(i - 207) / 8] >> u32 ((i - 207) % 8) & 1
    out[i] = out[j]
    out[j] = 1 + bit * (Q - 2)
  }
  ntt out
  out
}

-- Algorithm 36. At the upper edge of the field the high part wraps to zero.
fn high x u32 -> u32 = (x + Gamma2 - 1) / (2 * Gamma2) & 15

fn low x u32 -> u32 = sub x (high x * (2 * Gamma2))

fn commitmenthash mu str, highbits str -> arr 48 byte = {
  var stream = keccak.State { rate = 136 }
  keccak.absorbbytes stream mu
  keccak.absorbbytes stream highbits
  keccak.finish stream 0x1f
  var out = arr 48 byte
  keccak.squeeze stream out
  out
}

-- Algorithm 7. Examine every candidate coefficient before deciding whether
-- to retry. Serialize only an accepted, public signature.
fn attempt work ref Expanded, mu str, maskseed str, nonce int, out view byte -> bool = {
  var y = arr 5 Poly
  var yhat = arr 5 Poly
  for col in 0..5 {
    var stream = freshstream maskseed (nonce + col)
    var packed = arr 640 byte
    keccak.squeeze stream packed
    y[col] = unpack packed 20
    for i in 0..256 { y[col][i] = sub Gamma1 y[col][i] }
    yhat[col] = y[col]
    ntt yhat[col]
  }
  var w = arr 6 Poly
  var packedhigh = arr 768 byte
  for row in 0..6 {
    w[row] = rowproduct work.matrix[row] yhat
    inverse w[row]
    var h = arr 256 u32
    for i in 0..256 { h[i] = high w[row][i] }
    pack h 4 packedhigh[row * 128..(row + 1) * 128]
  }
  let hash = commitmenthash mu packedhigh
  let c = challenge hash
  var bad = u32 0
  for col in 0..5 {
    let cs = product c work.s1[col]
    for i in 0..256 {
      let z = add y[col][i] cs[i]
      bad = bad | exceeds z (Gamma1 - Beta)
      y[col][i] = sub Gamma1 z
    }
  }
  var weight = 0
  for row in 0..6 {
    let cs = product c work.s2[row]
    let ct = product c work.t0[row]
    for i in 0..256 {
      let r = sub w[row][i] cs[i]
      bad = bad | exceeds (low r) (Gamma2 - Beta) | exceeds ct[i] Gamma2
      let diff = high (add r ct[i]) ^ high r
      let hint = diff + 15 >> 4
      w[row][i] = hint
      weight = weight + int hint
    }
  }
  if bad != 0 || weight > 55 then return false
  for i in 0..48 { out[i] = hash[i] }
  for col in 0..5 { pack y[col] 20 out[48 + col * 640..48 + (col + 1) * 640] }
  var index = 0
  for row in 0..6 {
    for i in 0..256 {
      if w[row][i] == 1 then {
        out[3248 + index] = byte i
        index = index + 1
      }
    }
    out[3303 + row] = byte index
  }
  for i in index..55 { out[3248 + i] = 0 }
  true
}

-- The vault supplies fresh, independent 32-byte randomness for every call.
-- A 16-bit ExpandMask nonce covers 13107 attempts without reuse.
scrub fn sign seed str, context str, message str, randomness str, out view byte -> bool = {
  if seed.len != SeedBytes || context.len > 255 || randomness.len != 32 || out.len != SignatureBytes then return false
  var work = Expanded { }
  var pk = arr 1952 byte
  if !expand seed work pk then return false
  let mu = representative pk context message
  var stream = keccak.State { rate = 136 }
  keccak.absorbbytes stream work.key
  keccak.absorbbytes stream randomness
  keccak.absorbbytes stream mu
  keccak.finish stream 0x1f
  var maskseed = arr 64 byte
  keccak.squeeze stream maskseed
  for i in 0..13107 { if attempt work mu maskseed (5 * i) out then return true }
  false
}

-- Algorithms 8 and 21. Hints are canonical when row ends are monotonic,
-- indices strictly increase within a row and unused index bytes are zero.
scrub fn verify publickey str, context str, message str, signature str -> bool = {
  if publickey.len != PublicBytes || context.len > 255 || signature.len != SignatureBytes then return false
  var z = arr 5 Poly
  var bad = u32 0
  for col in 0..5 {
    z[col] = unpack signature[48 + col * 640..48 + (col + 1) * 640] 20
    for i in 0..256 {
      z[col][i] = sub Gamma1 z[col][i]
      bad = bad | exceeds z[col][i] (Gamma1 - Beta)
    }
    ntt z[col]
  }
  if bad != 0 then return false
  let c = challenge signature[0..48]
  var packedhigh = arr 768 byte
  var start = 0
  for row in 0..6 {
    let end = int signature[3303 + row]
    if end < start || end > 55 then return false
    var hints = arr 256 byte
    for j in start..end {
      let index = int signature[3248 + j]
      if j > start && signature[3248 + j - 1] >= byte index then return false
      hints[index] = 1
    }
    start = end
    var matrixrow = arr 5 Poly
    for col in 0..5 { matrixrow[col] = matrixpoly publickey[0..32] col row }
    var w = rowproduct matrixrow z
    var t1 = unpack publickey[32 + row * 320..32 + (row + 1) * 320] 10
    for i in 0..256 { t1[i] = t1[i] << 13 }
    ntt t1
    for i in 0..256 { w[i] = sub w[i] (mul c[i] t1[i]) }
    inverse w
    for i in 0..256 {
      let hi = high w[i]
      let lo = low w[i]
      w[i] = if hints[i] == 0 then hi else if lo > 0 && lo <= Q / 2 then hi + 1 & 15 else hi + 15 & 15
    }
    pack w 4 packedhigh[row * 128..(row + 1) * 128]
  }
  for j in start..55 { if signature[3248 + j] != 0 then return false }
  let expected = commitmenthash (representative publickey context message) packedhigh
  var difference = byte 0
  for i in 0..48 { difference = difference | signature[i] ^ expected[i] }
  difference == 0
}
