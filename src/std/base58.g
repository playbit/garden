-- Bytes in base58 (docs/home.md 2), how Home shows every hash and id: a
-- leading zero byte is a "1", and the rest the number the bytes make, the
-- first the most significant, in digits of 58 from ALPHABET, by long
-- division over the bytes, since the language has no big integers. At
-- most 46 bytes, which a hash's 32 are. 32 zero bytes are 32 "1"s; the
-- bytes 0x00 0x01 are "12"; "hello world"'s 11 bytes are "StV1DL6CwTryKyV".
fn encode b str -> buffer 64 byte = {
  assert b.len <= 46
  var digits = arr 64 byte
  var n = 0
  var zeros = 0
  while zeros < b.len && b[zeros] == 0 { zeros = zeros + 1 }
  for i in zeros..b.len {
    var carry = int b[i]
    for j in 0..n {
      carry = carry + int digits[j] * 256
      digits[j] = byte (carry % 58)
      carry = carry / 58
    }
    while carry > 0 {
      digits[n] = byte (carry % 58)
      n = n + 1
      carry = carry / 58
    }
  }
  var t = buffer 64 byte
  for _ in 0..zeros { push t 49 }
  var k = n - 1
  while k >= 0 {
    push t ALPHABET[int digits[k]]
    k = k - 1
  }
  t
}

const ALPHABET str = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

-- Decode a hash or Blob ID. Each leading zero byte needs its own '1'.
fn decode32 text str -> opt arr 32 byte = {
  if text.len < 32 || text.len > 44 then return None
  var zeros = 0
  while zeros < text.len && text[zeros] == ALPHABET[0] { zeros = zeros + 1 }
  if zeros > 32 then return None
  var bytes = arr 32 byte
  for c in text[zeros..text.len] {
    var carry = 0
    while carry < ALPHABET.len && ALPHABET[carry] != c { carry = carry + 1 }
    if carry == ALPHABET.len then return None
    for i in 0..32 - zeros {
      let k = 31 - i
      let v = int bytes[k] * 58 + carry
      bytes[k] = byte (v % 256)
      carry = v / 256
    }
    if carry != 0 then return None
  }
  if zeros < 32 && bytes[zeros] == 0 then return None
  Some bytes
}
