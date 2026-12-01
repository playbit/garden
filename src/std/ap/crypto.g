-- AES-256-GCM for a Garden source-hash envelope. The packet counter
-- is 00000000 || sequence_u64be. AAD binds both peer IDs and the topic.
type Keys = rec cipher arr 240 byte

fn schedule key str -> arr 240 byte = {
  assert key.len == 32
  var words = arr 240 byte
  for i in 0..32 { words[i] = key[i] }
  var rc = byte 1
  for word in 8..60 {
    let n = word * 4
    for i in 0..4 {
      var v = words[n - 4 + i]
      if word % 8 == 0 then {
        v = quic.crypto.sub words[n - 4 + (i + 1) % 4]
        if i == 0 then v = v ^ rc
      } else if word % 8 == 4 then v = quic.crypto.sub v
      words[n + i] = words[n - 32 + i] ^ v
    }
    if word % 8 == 0 then rc = quic.crypto.xtime rc
  }
  words
}

fn counter pn u64, n u32 -> arr 16 byte = {
  var block = arr 16 byte
  quic.crypto.putbe block[4..12] pn
  quic.crypto.putbe block[12..16] (u64 n)
  block
}

fn crypt keys ref Keys, pn u64, off int, body view byte = {
  var pos = 0
  while pos < body.len {
    let ctr = counter pn (u32 ((pos + off) / 16 + 2))
    let pad = quic.crypto.aes keys.cipher ctr
    for i in 0..16 { if pos + i < body.len then body[pos + i] = body[pos + i] ^ pad[i] }
    pos = pos + 16
  }
}

type GCM = rec h quic.crypto.Field, y quic.crypto.Field

fn start keys ref Keys, header str -> GCM = {
  use quic.crypto
  let hash = crypto.aes keys.cipher (arr 16 byte)
  let h = crypto.Field { crypto.paddedword hash 0, crypto.paddedword hash 8 }
  GCM { h, crypto.absorb crypto.Field { } h header }
}

fn update g ref GCM, keys ref Keys, pn u64, pos int, body view byte, decrypt bool = {
  if decrypt then g.y = quic.crypto.absorb g.y g.h body
  crypt keys pn pos body
  if !decrypt then g.y = quic.crypto.absorb g.y g.h body
}

fn finish g ref GCM, keys ref Keys, pn u64, aadsize int, total int -> arr 16 byte = {
  use quic.crypto
  let h = g.h
  var y = g.y
  y.hi = y.hi ^ u64 aadsize << 3
  y.lo = y.lo ^ u64 total << 3
  y = crypto.multiply y h
  var out = arr 16 byte
  crypto.putbe out[0..8] y.hi
  crypto.putbe out[8..16] y.lo
  let ctr = counter pn 1
  let mask = crypto.aes keys.cipher ctr
  for i in 0..16 { out[i] = out[i] ^ mask[i] }
  out
}

fn tag keys ref Keys, pn u64, header str, body str -> arr 16 byte = {
  var g = start keys header
  g.y = quic.crypto.absorb g.y g.h body
  finish g keys pn header.len body.len
}

-- The final 16 bytes hold the authentication tag.
fn seal keys ref Keys, pn u64, header str, body view byte -> bool = {
  if pn == 0 || body.len < 16 || body.len > 16400 || header.len > 65535 then return false
  let end = body.len - 16
  crypt keys pn 0 body[0..end]
  let t = tag keys pn header body[0..end]
  for i in 0..16 { body[end + i] = t[i] }
  true
}

-- Authentication precedes in-place decryption. A failed tag preserves
-- the supplied ciphertext and releases no plaintext.
fn open keys ref Keys, pn u64, header str, body view byte -> bool = {
  if pn == 0 || body.len < 16 || body.len > 16400 || header.len > 65535 then return false
  let end = body.len - 16
  let t = tag keys pn header body[0..end]
  var diff = byte 0
  for i in 0..16 { diff = diff | body[end + i] ^ t[i] }
  if diff != 0 then return false
  crypt keys pn 0 body[0..end]
  true
}
