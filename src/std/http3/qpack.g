-- RFC 9204 sections 4.5 and 4.6. A decoder with no dynamic table needs
-- indexed static fields and the two literal representations with static or
-- literal names. Input and decoded output are bounded by the field section.
-- Nine base-128 digits suffice for the 62-bit QPACK range.
fn prefixed data str, pos ref int, mask int -> int = {
  if copy pos >= data.len then return -1
  var value = int (data[copy pos] & byte mask)
  pos = copy pos + 1
  if value != mask then return value
  var scale = 1
  for i in 0..9 {
    if copy pos >= data.len then return -1
    let b = int data[copy pos]
    pos = copy pos + 1
    let digit = b % 128
    if digit > (0x3fffffffffffffff - value) / scale then return -1
    value = value + digit * scale
    if b < 128 then return value
    if i < 8 then scale = scale * 128
  }
  -1
}

fn digit c byte -> int = if c <= 57 then int c - 48 else int c - 87
fn hexbyte text str, n int -> int = 16 * digit text[2 * n] + digit text[2 * n + 1]

-- Canonical prefix-code counts by bit length and symbols in code order.
-- RFC 7541 Appendix B. The all-ones 30-bit EOS is excluded.
fn huffman data str -> opt buffer byte = {
  var out = buffer byte
  var bits = 0
  var code = 0
  var first = 0
  var index = 0
  for b in data {
    for shift in 0..8 {
      bits = bits + 1
      code = code * 2 + int (b >> byte (7 - shift) & 1)
      first = first * 2
      let count = hexbyte COUNTS bits
      if code >= first && code - first < count then {
        push out (byte (hexbyte SYMBOLS (index + code - first)))
        bits = 0
        code = 0
        first = 0
        index = 0
      } else {
        if bits == 30 then return None
        first = first + count
        index = index + count
      }
    }
  }
  if bits > 7 || code != int (u64 1 << u64 bits) - 1 then return None
  Some out
}

fn string data str, pos ref int, mask int -> opt buffer byte = {
  if copy pos >= data.len then return None
  let compressed = data[copy pos] & byte (mask + 1) != 0
  let n = prefixed data pos mask
  if n < 0 || n > data.len - copy pos then return None
  let start = copy pos
  pos = start + n
  if compressed then return huffman data[start..start + n]
  var bytes = buffer byte
  for b in data[start..start + n] { push bytes b }
  Some bytes
}

fn decimal bytestext str -> int = {
  if bytestext.len == 0 then return -1
  var value = 0
  for b in bytestext {
    let digit = int b - 48
    if digit < 0 || digit > 9 || value > (0x7fffffffffffffff - digit) / 10 then return -1
    value = value * 10 + digit
  }
  value
}

fn fieldname name str -> bool = {
  if name.len == 0 then return false
  for i in 0..name.len {
    let b = name[i]
    if b >= 97 && b <= 122 || b >= 48 && b <= 57 || i == 0 && b == 58 then continue
    var punctuation = false
    for c in "!#$%&'*+-.^_`|~" { punctuation = punctuation || b == c }
    if !punctuation then return false
  }
  true
}

-- The two runs of :status entries in RFC 9204 Appendix A.
fn status index int -> int = {
  let values = "103 200 304 404 503 100 204 206 302 400 403 421 425 500"
  var i = 0
  if index >= 24 && index <= 28 then i = index - 24 else if index >= 63 && index <= 71 then i = 5 + index - 63 else return 0
  decimal values[i * 4..i * 4 + 3]
}

-- HTTP field-content permits SP and HTAB only inside a nonempty value.
fn fieldvalue value str -> bool = {
  if value.len == 0 then return true
  if value[0] <= 32 || value[value.len - 1] <= 32 then return false
  for b in value { if b < 32 && b != 9 || b == 127 then return false }
  true
}

-- With zero inserts a static field section may use any nonnegative
-- Base (RFC 9204 section 4.5.1.2). Consume the full Delta Base.
fn response data str, trailer bool, length ref int -> int = {
  if data.len < 2 || data[0] != 0 || data[1] & 128 != 0 then return -DECOMPRESSION_FAILED
  var pos = 1
  if prefixed data pos 127 < 0 then return -DECOMPRESSION_FAILED
  var code = 0
  var regular = trailer
  length = -1
  var identity = true
  while pos < data.len {
    let kind = data[pos]
    var index = -1
    var name = buffer byte
    let indexed = kind & 128 != 0
    if indexed then {
      if kind & 64 == 0 then return -DECOMPRESSION_FAILED
      index = prefixed data pos 63
    } else if kind & 64 != 0 then {
      if kind & 16 == 0 then return -DECOMPRESSION_FAILED
      index = prefixed data pos 15
    } else if kind & 32 != 0 then {
      if let value = string data pos 7 then name = value else return -DECOMPRESSION_FAILED
      if !fieldname name then return -MESSAGE_ERROR
    } else return -DECOMPRESSION_FAILED
    if name.len == 0 && (index < 0 || index > 98) then return -DECOMPRESSION_FAILED
    var value = buffer byte
    if !indexed then {
      if let v = string data pos 127 then value = v else return -DECOMPRESSION_FAILED
      if !fieldvalue value then return -MESSAGE_ERROR
    }
    let indexedcode = status index
    if indexedcode != 0 || ap.equal name ":status" then {
      if regular || code != 0 then return -MESSAGE_ERROR
      if indexed then {
        code = indexedcode
      } else {
        if value.len != 3 then return -MESSAGE_ERROR
        code = decimal value
        if code < 100 || code > 599 then return -MESSAGE_ERROR
      }
    } else {
      if index == 0 || index == 1 || index >= 15 && index <= 23 || name.len > 0 && name[0] == 58 then return -MESSAGE_ERROR
      if ap.equal name "connection" || ap.equal name "keep-alive" || ap.equal name "proxy-connection" || ap.equal name "transfer-encoding" || ap.equal name "upgrade" || ap.equal name "te" then return -MESSAGE_ERROR
      regular = true
      if index == 4 || ap.equal name "content-length" then {
        if trailer || copy length >= 0 || code >= 100 && code < 200 || code == 204 then return -MESSAGE_ERROR
        length = if indexed then 0 else decimal value
        if copy length < 0 then return -MESSAGE_ERROR
      }
      if index == 42 || index == 43 || ap.equal name "content-encoding" then {
        if indexed || value.len != 8 then identity = false else {
          for i in 0..8 { if quic.x509.lower value[i] != "identity"[i] then identity = false }
        }
      }
    }
  }
  if !trailer && (code == 0 || code == 101) then return -MESSAGE_ERROR
  if !identity && (trailer || code == 200) then return -2
  if trailer then 200 else code
}

const COUNTS str = "00000000000a1a20060005030206020300000003080d1a1d0c040f131d0003"
const SYMBOLS str = "303132616365696f737420252d2e2f333435363738393d415f62646667686c6d6e7072753a42434445464748494a4b4c4d4e4f5051525354555657596a6b71767778797a262a2c3b585a212228293f272b7c233e0024405b5d7e5e7d3c607b5cc3d0808283a2b8c2e0e299a1a7acb0b1b3d1d8d9e3e5e68184858688929a9ca0a3a4a9aaadb2b5b9babbbdbec4c6e4e8e90187898a8b8c8d8f93959697989b9d9ea5a6a8aeafb4b6b7bcbfc5e7ef098e9091949fabced7e1ecedc7cfeaebc0c1c8c9cacdd2d5dadbeef0f2f3ffcbccd3d4d6dddedff1f4f5f6f7f8fafbfcfdfe020304050607080b0c0e0f1011121314151718191a1b1c1d1e1f7fdcf90a0d16"
