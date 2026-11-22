-- Ed25519 account proofs. Field operations and SHA-512 are shared with
-- Garden's TLS verifier. Signing always visits every bit and table index.
fn basepoint scalar str -> arr 32 byte = {
  assert scalar.len == 32
  var q = quic.ed25519.identity ()
  for i in 0..256 {
    let j = 255 - i
    let bit = u64 (scalar[j / 8] >> byte (j % 8) & 1)
    q = quic.ed25519.sum q q
    var sum = quic.ed25519.sum q quic.ed25519.base
    quic.x25519.swap q.x sum.x bit
    quic.x25519.swap q.y sum.y bit
    quic.x25519.swap q.z sum.z bit
    quic.x25519.swap q.t sum.t bit
  }
  var inverse = quic.x25519.inverse q.z
  var x = quic.x25519.multiply q.x inverse
  var y = quic.x25519.multiply q.y inverse
  let parity = quic.x25519.pack x
  var encoded = quic.x25519.pack y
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
      let d = 256 + int r[k] - int quic.ed25519.order[k] - borrow
      sub[k] = byte (d % 256)
      borrow = 1 - d / 256
    }
    let mask = byte ((1 - borrow) * 255)
    for k in 0..32 { r[k] = r[k] ^ (r[k] ^ sub[k]) & mask }
  }
  r
}

fn signature seed str, message str -> arr 64 byte = {
  assert seed.len == 16
  let prk = quic.crypto.hmac "app.playbit.account-key.v1" seed
  var info = buffer 64 byte
  for b in "app.playbit.account.signing.v1" { push info b }
  push info 1
  let signingseed = quic.crypto.hmac prk info
  var hash = quic.sha512.start ()
  quic.sha512.update hash signingseed
  var expanded = quic.sha512.finish hash
  expanded[0] = expanded[0] & 248
  expanded[31] = expanded[31] & 63 | 64
  let public = basepoint expanded[0..32]
  hash = quic.sha512.start ()
  quic.sha512.update hash expanded[32..64]
  quic.sha512.update hash message
  let nonce = reduce (quic.sha512.finish hash)
  let point = basepoint nonce
  hash = quic.sha512.start ()
  quic.sha512.update hash point
  quic.sha512.update hash public
  quic.sha512.update hash message
  let challenge = reduce (quic.sha512.finish hash)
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
