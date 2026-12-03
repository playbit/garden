-- Ed25519 signing (RFC 8032 section 5.1.6) for the vault's key items.
-- Field operations and SHA-512 are shared with Garden's TLS verifier.
-- Signing always visits every bit and table index.
fn basepoint scalar str -> arr 32 byte = {
  use std.quic.x25519 std.quic std.quic.ed25519
  assert scalar.len == 32
  var q = ed25519.identity ()
  for i in 0..256 {
    let j = 255 - i
    let bit = u64 (scalar[j / 8] >> byte (j % 8) & 1)
    q = ed25519.sum q q
    var sum = ed25519.sum q ed25519.base
    x25519.swap q.x sum.x bit
    x25519.swap q.y sum.y bit
    x25519.swap q.z sum.z bit
    x25519.swap q.t sum.t bit
  }
  var inverse = x25519.inverse q.z
  var x = x25519.multiply q.x inverse
  var y = x25519.multiply q.y inverse
  let parity = x25519.pack x
  var encoded = x25519.pack y
  encoded[31] = encoded[31] | (parity[0] & 1) << 7
  encoded
}

-- Shift in a little-endian scalar one bit at a time. Before each shift
-- r < L, so only one conditional subtraction is necessary afterwards.
fn reduce wide str -> arr 32 byte = {
  var r = arr 32 byte
  for i in 0..wide.len * 8 {
    let j = wide.len * 8 - 1 - i
    var carry = wide[j / 8] >> byte (j % 8) & 1
    var borrow = 0
    var sub = arr 32 byte
    for k in 0..32 {
      let next = r[k] >> 7
      r[k] = r[k] << 1 | carry
      carry = next
      let d = 256 + int r[k] - int std.quic.ed25519.order[k] - borrow
      sub[k] = byte (d % 256)
      borrow = 1 - d / 256
    }
    let mask = byte ((1 - borrow) * 255)
    for k in 0..32 { r[k] = r[k] ^ (r[k] ^ sub[k]) & mask }
  }
  r
}

-- The clamped scalar and private signing prefix of RFC 8032 section 5.1.5.
fn expandseed seed str -> arr 64 byte = {
  use std.quic.sha512
  assert seed.len == 32
  var hash = sha512.start ()
  sha512.update hash seed
  var expanded = sha512.finish hash
  expanded[0] = expanded[0] & 248
  expanded[31] = expanded[31] & 63 | 64
  expanded
}

fn signature seed str, message str -> arr 64 byte = {
  use std.quic.sha512
  let expanded = expandseed seed
  let public = basepoint expanded[0..32]
  var hash = sha512.start ()
  sha512.update hash expanded[32..64]
  sha512.update hash message
  let nonce = reduce (sha512.finish hash)
  let point = basepoint nonce
  hash = sha512.start ()
  sha512.update hash point
  sha512.update hash public
  sha512.update hash message
  let challenge = reduce (sha512.finish hash)
  var product = arr 64 int
  for i in 0..32 {
    product[i] = product[i] + int nonce[i]
    for j in 0..32 { product[i + j] = product[i + j] + int challenge[i] * int expanded[j] }
  }
  var wide = arr 64 byte
  for i in 0..64 {
    wide[i] = byte (product[i] % 256)
    if i < 63 then product[i + 1] = product[i + 1] + product[i] / 256
  }
  let response = reduce wide
  var sig = arr 64 byte
  for i in 0..32 {
    sig[i] = point[i]
    sig[i + 32] = response[i]
  }
  sig
}
