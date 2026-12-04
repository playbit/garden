-- RFC 9001 QUIC v1 packet protection for TLS_AES_128_GCM_SHA256.
-- Keys stay with the connection. All lengths and offsets refer to bytes.

type Keys = rec cipher arr 176 byte, iv arr 12 byte, hp arr 176 byte

-- HMAC-SHA256 used by HKDF. Its callers pass a salt or SHA-256 secret,
-- and at most one encoded TLS HkdfLabel plus the HKDF block number.
fn hmac key str, message str -> arr 32 byte = {
  assert key.len <= 64 && message.len <= 515
  var inner = buffer 579 byte
  var outer = buffer 96 byte
  for i in 0..64 {
    let b = if i < key.len then key[i] else byte 0
    push inner (b ^ 0x36)
    push outer (b ^ 0x5c)
  }
  for b in message { push inner b }
  let first = sha256 inner
  for b in first { push outer b }
  sha256 outer
}

-- RFC 8446 section 7.1. For these keys one HKDF block suffices.
-- The first size bytes are the result.
fn expand secret str, label str, context str, size int -> arr 32 byte = {
  assert size > 0 && size <= 32 && label.len > 0 && label.len <= 249 && context.len <= 255
  var info = buffer 515 byte
  push info 0
  push info (byte size)
  push info (byte (6 + label.len))
  for b in "tls13 " { push info b }
  for b in label { push info b }
  push info (byte context.len)
  for b in context { push info b }
  push info 1
  hmac secret info
}

fn putbe dst view byte, number u64 = {
  assert dst.len <= 8
  var n = number
  for i in 0..dst.len {
    dst[dst.len - 1 - i] = byte (n & 255)
    n = n >> 8
  }
}

fn initial dcid str, server bool -> Keys = {
  assert dcid.len <= 20
  var salt = arr 20 byte
  putbe salt[0..8] 0x38762cf7f55934b3
  putbe salt[8..16] 0x4d179ae6a4c80cad
  putbe salt[16..20] 0xccbb7f0a
  let prk = hmac salt dcid
  let secret = expand prk (if server then "server in" else "client in") "" 32
  traffic secret
}

fn traffic secret str -> Keys = {
  let key = expand secret "quic key" "" 16
  let iv = expand secret "quic iv" "" 12
  let hp = expand secret "quic hp" "" 16
  var keys = Keys { }
  keys.cipher = schedule key[0..16]
  keys.hp = schedule hp[0..16]
  for i in 0..12 { keys.iv[i] = iv[i] }
  keys
}

-- FIPS 197 AES-128. The substitution uses arithmetic in GF(2^8)
-- with fixed iteration counts and key-independent memory addresses.
fn xtime x byte -> byte = x << 1 ^ 0x1b * (x >> 7)

fn mul8 a byte, b byte -> byte = {
  var x = a
  var y = b
  var z = byte 0
  for _ in 0..8 {
    z = z ^ x & 0xff * (y & 1)
    x = xtime x
    y = y >> 1
  }
  z
}

fn sub x byte -> byte = {
  let x2 = mul8 x x
  let x3 = mul8 x2 x
  let x6 = mul8 x3 x3
  let x12 = mul8 x6 x6
  let x15 = mul8 x12 x3
  let x30 = mul8 x15 x15
  let x60 = mul8 x30 x30
  let x120 = mul8 x60 x60
  let x240 = mul8 x120 x120
  let y = mul8 (mul8 x240 x12) x2
  y ^ (y << 1 | y >> 7) ^ (y << 2 | y >> 6) ^ (y << 3 | y >> 5) ^ (y << 4 | y >> 4) ^ 0x63
}

fn schedule key str -> arr 176 byte = {
  assert key.len == 16
  var words = arr 176 byte
  for i in 0..16 { words[i] = key[i] }
  var rc = byte 1
  for r in 1..11 {
    let n = r * 16
    for i in 0..4 {
      let t = sub words[n - 4 + (i + 1) % 4]
      words[n + i] = words[n - 16 + i] ^ t
    }
    words[n] = words[n] ^ rc
    rc = xtime rc
    for i in 4..16 { words[n + i] = words[n - 16 + i] ^ words[n + i - 4] }
  }
  words
}

fn aes rounds str, block str -> arr 16 byte = {
  assert (rounds.len == 176 || rounds.len == 240) && block.len == 16
  let count = rounds.len / 16 - 1
  var s = arr 16 byte
  for i in 0..16 { s[i] = block[i] ^ rounds[i] }
  for r in 1..count + 1 {
    var shifted = arr 16 byte
    for col in 0..4 {
      for row in 0..4 { shifted[4 * col + row] = sub s[4 * ((col + row) % 4) + row] }
    }
    for col in 0..4 {
      let k = 4 * col
      let sum = shifted[k] ^ shifted[k + 1] ^ shifted[k + 2] ^ shifted[k + 3]
      for row in 0..4 {
        let v = shifted[k + row]
        let mix = if r == count then byte 0 else sum ^ xtime (v ^ shifted[k + (row + 1) % 4])
        s[k + row] = v ^ mix ^ rounds[16 * r + k + row]
      }
    }
  }
  s
}

type Field = rec hi u64, lo u64

-- NIST SP 800-38D algorithms 1 and 2. MSB first, with reduction
-- by x^128 + x^7 + x^2 + x + 1 in the reflected representation.
fn multiply x Field, h Field -> Field = {
  var bits = x
  var v = h
  var z = Field { }
  for _ in 0..128 {
    let mask = (bits.hi >> 63) * 0xffffffffffffffff
    z.hi = z.hi ^ v.hi & mask
    z.lo = z.lo ^ v.lo & mask
    bits.hi = bits.hi << 1 | bits.lo >> 63
    bits.lo = bits.lo << 1
    let rem = (v.lo & 1) * 0xe100000000000000
    v.lo = v.lo >> 1 | v.hi << 63
    v.hi = v.hi >> 1 ^ rem
  }
  z
}

fn paddedword bytes str, pos int -> u64 = {
  var n = u64 0
  for i in 0..8 {
    n = n << 8
    if pos + i < bytes.len then n = n | u64 bytes[pos + i]
  }
  n
}

fn absorb state Field, h Field, data str -> Field = {
  var y = state
  var pos = 0
  while pos < data.len {
    y.hi = y.hi ^ paddedword data pos
    y.lo = y.lo ^ paddedword data (pos + 8)
    y = multiply y h
    pos = pos + 16
  }
  y
}

fn counter iv str, pn u64, n u32 -> arr 16 byte = {
  var block = arr 16 byte
  putbe block[4..12] pn
  for i in 0..12 { block[i] = block[i] ^ iv[i] }
  putbe block[12..16] (u64 n)
  block
}

fn gcmcrypt rounds str, iv str, pn u64, body view byte = {
  var pos = 0
  while pos < body.len {
    let ctr = counter iv pn (u32 (pos / 16 + 2))
    let pad = aes rounds ctr
    for i in 0..16 { if pos + i < body.len then body[pos + i] = body[pos + i] ^ pad[i] }
    pos = pos + 16
  }
}

fn gcmtag rounds str, iv str, pn u64, header str, body str -> arr 16 byte = {
  let zero = arr 16 byte
  let hash = aes rounds zero
  let h = Field { paddedword hash 0, paddedword hash 8 }
  var y = absorb (absorb Field { } h header) h body
  y.hi = y.hi ^ u64 header.len << 3
  y.lo = y.lo ^ u64 body.len << 3
  y = multiply y h
  var out = arr 16 byte
  putbe out[0..8] y.hi
  putbe out[8..16] y.lo
  let ctr = counter iv pn 1
  let mask = aes rounds ctr
  for i in 0..16 { out[i] = out[i] ^ mask[i] }
  out
}

-- AES-GCM with the caller's expanded AES-128 or AES-256 key and 96-bit
-- IV. The low 64 bits of the IV are XORed with the record sequence number.
fn gcmseal rounds str, iv str, pn u64, header str, body view byte -> bool = {
  if iv.len != 12 || rounds.len != 176 && rounds.len != 240 then return false
  if body.len < 16 || body.len > 65535 || header.len > 65535 then return false
  let end = body.len - 16
  gcmcrypt rounds iv pn body[0..end]
  let t = gcmtag rounds iv pn header body[0..end]
  for i in 0..16 { body[end + i] = t[i] }
  true
}

-- Authentication precedes in-place decryption. A failed tag preserves
-- the supplied ciphertext and releases no plaintext.
fn gcmopen rounds str, iv str, pn u64, header str, body view byte -> bool = {
  if iv.len != 12 || rounds.len != 176 && rounds.len != 240 then return false
  if body.len < 16 || body.len > 65535 || header.len > 65535 then return false
  let end = body.len - 16
  let t = gcmtag rounds iv pn header body[0..end]
  var diff = byte 0
  for i in 0..16 { diff = diff | body[end + i] ^ t[i] }
  if diff != 0 then return false
  gcmcrypt rounds iv pn body[0..end]
  true
}

fn tag keys ref Keys, pn u64, header str, body str -> arr 16 byte = gcmtag keys.cipher keys.iv pn header body

-- QUIC supplies the unprotected header and the reconstructed packet number.
fn seal keys ref Keys, pn u64, header str, body view byte -> bool = pn < 0x4000000000000000 && gcmseal keys.cipher keys.iv pn header body

fn open keys ref Keys, pn u64, header str, body view byte -> bool = pn < 0x4000000000000000 && gcmopen keys.cipher keys.iv pn header body

-- RFC 9001 section 9.5. The protected length can move the boundary
-- between GCM's associated data and ciphertext by up to three bytes.
-- Evaluate all four public splits before selecting the tag. Even an
-- out-of-range reconstructed number goes through authentication.
fn openpacket keys ref Keys, pn int, packet view byte, offset int, width int -> bool = {
  assert offset >= 1 && offset <= packet.len - 20 && width >= 1 && width <= 4
  let end = packet.len - 16
  let nonce = u64 (if pn >= 0 then pn else 0)
  var expected = arr 16 byte
  for candidate in 1..5 {
    let n = offset + candidate
    let t = tag keys nonce packet[0..n] packet[n..end]
    let mask = if width == candidate then byte 255 else byte 0
    for j in 0..16 { expected[j] = expected[j] | t[j] & mask }
  }
  var diff = byte 0
  for j in 0..16 { diff = diff | expected[j] ^ packet[end + j] }
  if diff != 0 || pn < 0 then return false
  gcmcrypt keys.cipher keys.iv nonce packet[offset + width..end]
  true
}

-- RFC 9001 section 5.4. The sample always starts four bytes past the
-- packet-number offset, independent of the packet-number width.
fn header keys ref Keys, packet view byte, pnoff int, unprotect bool -> bool = {
  if pnoff < 1 || pnoff > packet.len - 20 then return false
  let mask = aes keys.hp packet[pnoff + 4..pnoff + 20]
  let bits = if packet[0] & 0x80 == 0 then byte 31 else byte 15
  let first = packet[0] ^ mask[0] & bits
  let width = 1 + int ((if unprotect then first else packet[0]) & 3)
  packet[0] = first
  for i in 0..4 {
    let keep = if i < width then byte 255 else byte 0
    packet[pnoff + i] = packet[pnoff + i] ^ mask[1 + i] & keep
  }
  true
}
