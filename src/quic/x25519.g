-- RFC 7748 section 5. Field elements use 16 little-endian radix-2^16
-- limbs, with 15 bits in the high limb, modulo 2^255 - 19.
type Fe = rec limb arr 16 u64

-- Folding a product gives limbs below 2^42. One pass leaves at most
-- 19 times its top carry in limb zero, a second can wrap at most once.
fn reduce x ref Fe = {
  for pass in 0..3 {
    for i in 0..15 {
      x.limb[i + 1] = x.limb[i + 1] + (x.limb[i] >> 16)
      x.limb[i] = x.limb[i] & 65535
    }
    x.limb[0] = x.limb[0] + 19 * (x.limb[15] >> 15)
    x.limb[15] = x.limb[15] & 32767
  }
}

fn add a ref Fe, b ref Fe -> Fe = {
  var out = Fe { }
  for i in 0..16 { out.limb[i] = a.limb[i] + b.limb[i] }
  reduce out
  out
}

fn subtract a ref Fe, b ref Fe -> Fe = {
  var out = Fe { }
  for i in 0..16 {
    let twice = if i == 0 then u64 131034 else if i == 15 then u64 65534 else u64 131070
    out.limb[i] = a.limb[i] + twice - b.limb[i]
  }
  reduce out
  out
}

fn multiply a ref Fe, b ref Fe -> Fe = {
  var p = arr 31 u64
  for i in 0..16 { for j in 0..16 { p[i + j] = p[i + j] + a.limb[i] * b.limb[j] } }
  var out = Fe { }
  for i in 0..15 { out.limb[i] = p[i] + 38 * p[i + 16] }
  out.limb[15] = p[15]
  reduce out
  out
}

fn timesa24 a ref Fe -> Fe = {
  var out = Fe { }
  for i in 0..16 { out.limb[i] = a.limb[i] * 121665 }
  reduce out
  out
}

fn squares a ref Fe, count int -> Fe = {
  var v = copy a
  for i in 0..count { v = multiply v v }
  v
}

-- Fermat inversion. zN denotes z^(2^N - 1) from z5 onward.
fn inverse z ref Fe -> Fe = {
  var zz = multiply z z
  var fourth = squares zz 2
  var ninth = multiply fourth z
  var eleventh = multiply zz ninth
  var power = squares eleventh 1
  var z5 = multiply power ninth
  power = squares z5 5
  var z10 = multiply power z5
  power = squares z10 10
  var z20 = multiply power z10
  power = squares z20 20
  var z40 = multiply power z20
  power = squares z40 10
  var z50 = multiply power z10
  power = squares z50 50
  var z100 = multiply power z50
  power = squares z100 100
  var z200 = multiply power z100
  power = squares z200 50
  var z250 = multiply power z50
  power = squares z250 5
  multiply power eleventh
}

fn swap a ref Fe, b ref Fe, bit u64 = {
  let mask = bit * 0xffffffffffffffff
  for i in 0..16 {
    let x = (a.limb[i] ^ b.limb[i]) & mask
    a.limb[i] = a.limb[i] ^ x
    b.limb[i] = b.limb[i] ^ x
  }
}

-- Adding 19 carries out of bit 254 exactly when x >= p. In that
-- case the low 255 bits of the sum are the canonical representative.
fn pack x ref Fe -> arr 32 byte = {
  var t = copy x
  t.limb[0] = t.limb[0] + 19
  for i in 0..15 {
    t.limb[i + 1] = t.limb[i + 1] + (t.limb[i] >> 16)
    t.limb[i] = t.limb[i] & 65535
  }
  let mask = (t.limb[15] >> 15) * 0xffffffffffffffff
  t.limb[15] = t.limb[15] & 32767
  var bytes = arr 32 byte
  for i in 0..16 {
    let v = x.limb[i] ^ (x.limb[i] ^ t.limb[i]) & mask
    bytes[2 * i] = byte (v & 255)
    bytes[2 * i + 1] = byte (v >> 8)
  }
  bytes
}

-- The Montgomery ladder uses the same field operations and array
-- indices for each scalar bit. Return false on the all-zero result
-- TLS rejects (RFC 8446 section 7.4.2) and preserve the caller's output.
fn agree scalar str, peer str, shared view byte -> bool = {
  if scalar.len != 32 || peer.len != 32 || shared.len != 32 then return false
  var x1 = Fe { }
  var k = arr 32 byte
  for i in 0..32 { k[i] = scalar[i] }
  k[0] = k[0] & 248
  k[31] = k[31] & 127 | 64
  for i in 0..16 { x1.limb[i] = u64 peer[2 * i] | u64 peer[2 * i + 1] << 8 }
  x1.limb[15] = x1.limb[15] & 32767
  var x2 = Fe { }
  x2.limb[0] = 1
  var z2 = Fe { }
  var x3 = x1
  var z3 = x2
  var last = u64 0
  for round in 0..255 {
    let pos = 254 - round
    let bit = u64 (k[pos / 8] >> byte (pos % 8) & 1)
    swap x2 x3 (last ^ bit)
    swap z2 z3 (last ^ bit)
    last = bit
    var a = add x2 z2
    var aa = multiply a a
    var b = subtract x2 z2
    var bb = multiply b b
    var e = subtract aa bb
    var c = add x3 z3
    var d = subtract x3 z3
    var da = multiply d a
    var cb = multiply c b
    var sum = add da cb
    var diff = subtract da cb
    x3 = multiply sum sum
    var diff2 = multiply diff diff
    z3 = multiply x1 diff2
    x2 = multiply aa bb
    var scaled = timesa24 e
    var term = add aa scaled
    z2 = multiply e term
  }
  swap x2 x3 last
  swap z2 z3 last
  var inv = inverse z2
  var x = multiply x2 inv
  let out = pack x
  var any = byte 0
  for b in out { any = any | b }
  if any == 0 then return false
  for i in 0..32 { shared[i] = out[i] }
  true
}
