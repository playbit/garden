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
