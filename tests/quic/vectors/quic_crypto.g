-- RFC 9001 Appendix A.2 and A.3. Each digest covers the complete
-- published protected packet, including client Initial padding.

const CLIENT_HEADER str = "c300000001088394c8f03e5157080000449e00000002"
const CLIENT_DATA str = "060040f1010000ed0303ebf8fa56f12939b9584a3896472ec40bb863cfd3e86804fe3a47f06a2b69484c00000413011302010000c000000010000e00000b6578616d706c652e636f6dff01000100000a00080006001d0017001800100007000504616c706e000500050100000000003300260024001d00209370b2c9caa47fbabaf4559fedba753de171fa71f50f1ce15d43e994ec74d748002b0003020304000d0010000e0403050306030203080408050806002d00020101001c00024001003900320408ffffffffffffffff05048000ffff07048000ffff0801100104800075300901100f088394c8f03e51570806048000ffff"
const CLIENT_HASH str = "73fa0210cb4a5a17dc10b9dc98e5cc359ba1c20fe7c0e93a9e1dcb473c37e097"
const SERVER_HEADER str = "c1000000010008f067a5502a4262b50040750001"
const SERVER_DATA str = "02000000000600405a020000560303eefce7f7b37ba1d1632e96677825ddf73988cfc79825df566dc5430b9a045a1200130100002e00330024001d00209d3c940d89690b84d08a60993c144eca684d1081287c834d5311bcf32bb9da1a002b00020304"
const SERVER_HASH str = "44ede2b08034f8a36d9670009be588c83f5a66d4753004531750d15915dc374d"

fn digit c byte -> byte = {
  if c >= 48 && c <= 57 then return c - 48
  assert c >= 97 && c <= 102
  c - 87
}

fn unhex text str, dst view byte = {
  assert text.len % 2 == 0 && text.len / 2 <= dst.len
  for i in 0..text.len / 2 { dst[i] = digit text[i * 2] << 4 | digit text[i * 2 + 1] }
}

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn vector server bool, header str, data str, wanted str, size int, width int, pn u64 = {
  var dcid = arr 8 byte
  unhex "8394c8f03e515708" dcid
  var keys = std.quic.crypto.initial dcid server
  var packet = arr 1200 byte
  let head = header.len / 2
  unhex header packet[0..head]
  unhex data packet[head..size - 16]
  let plain = sha256 packet[0..size - 16]
  assert std.quic.crypto.seal keys pn packet[0..head] packet[head..size]
  assert std.quic.crypto.header keys packet[0..size] (head - width) false
  var digest = arr 32 byte
  unhex wanted digest
  assert same digest (sha256 packet[0..size])
  assert std.quic.crypto.header keys packet[0..size] (head - width) true
  packet[size - 1] = packet[size - 1] ^ 1
  let bad = sha256 packet[0..size]
  assert !std.quic.crypto.open keys pn packet[0..head] packet[head..size]
  assert same bad (sha256 packet[0..size])
  packet[size - 1] = packet[size - 1] ^ 1
  assert !std.quic.crypto.open keys (pn + 1) packet[0..head] packet[head..size]
  assert std.quic.crypto.open keys pn packet[0..head] packet[head..size]
  assert same plain (sha256 packet[0..size - 16])
  assert !std.quic.crypto.header keys packet[0..head + 3] (head - width) true
}

-- RFC 7748 sections 5.2 and 6.1. Public keys exercise both scalar
-- clamping and the little-endian representation of field elements.
fn agreement = {
  var a = arr 32 byte
  var b = arr 32 byte
  var apub = arr 32 byte
  var bpub = arr 32 byte
  var expected = arr 32 byte
  var got = arr 32 byte
  var base = arr 32 byte
  base[0] = 9
  unhex "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a" a
  unhex "5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb" b
  unhex "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a" apub
  unhex "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f" bpub
  unhex "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742" expected
  assert std.quic.x25519.agree a base got
  assert same got apub
  assert std.quic.x25519.agree b base got
  assert same got bpub
  assert std.quic.x25519.agree a bpub got
  assert same got expected
  assert std.quic.x25519.agree b apub got
  assert same got expected
  bpub[31] = bpub[31] | 128
  assert std.quic.x25519.agree a bpub got
  assert same got expected
  let low = arr 32 byte
  assert !std.quic.x25519.agree a low got
  assert same got expected
  unhex "422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079" expected
  assert std.quic.x25519.agree base base got
  assert same got expected
}

fn hashes = {
  var expected = arr 64 byte
  var hash = std.quic.sha512.start ()
  std.quic.sha512.update hash "a"
  std.quic.sha512.update hash "bc"
  unhex "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f" expected
  assert same expected (std.quic.sha512.finish hash)
  hash = std.quic.sha512.start ()
  let zero = arr 112 byte
  std.quic.sha512.update hash zero
  unhex "2be2e788c8a8adeaa9c89a7f78904cacea6e39297d75e0573a73c756234534d6627ab4156b48a6657b29ab8beb73334040ad39ead81446bb09c70704ec707952" expected
  assert same expected (std.quic.sha512.finish hash)
  unhex "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7" expected
  assert same expected[0..48] (std.quic.sha512.sha384 "abc")
  unhex "3e0cbf3aee0e3aa70415beae1bd12dd7db821efa446440f12132edffce76f635e53526a111491e75ee8e27b9700eec20" expected
  assert same expected[0..48] (std.quic.sha512.sha384 zero)
}

-- RFC 8032 section 7.1. A modified message or scalar, a noncanonical
-- encoding and the identity key each fail verification.
fn signatures = {
  var key = arr 32 byte
  var sig = arr 64 byte
  unhex "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a" key
  unhex "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b" sig
  assert std.quic.ed25519.verify key "" sig
  assert !std.quic.ed25519.verify key "x" sig
  sig[63] = sig[63] ^ 128
  assert !std.quic.ed25519.verify key "" sig
  unhex "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c" key
  unhex "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00" sig
  assert std.quic.ed25519.verify key "r" sig
  sig[40] = sig[40] ^ 1
  assert !std.quic.ed25519.verify key "r" sig
  var id = arr 32 byte
  id[0] = 1
  var forged = arr 64 byte
  forged[0] = 1
  assert !std.quic.ed25519.verify id "" forged
  unhex "edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f" key
  assert !std.quic.ed25519.verify key "" forged
}

fn main = {
  hashes ()
  signatures ()
  agreement ()
  vector false CLIENT_HEADER CLIENT_DATA CLIENT_HASH 1200 4 2
  vector true SERVER_HEADER SERVER_DATA SERVER_HASH 135 2 1
  print "quic_crypto: SHA-512, SHA-384, RFC 8032 signatures, RFC 7748 agreement and both RFC 9001 Initial packets matched, tag and packet number checked\n"
}
