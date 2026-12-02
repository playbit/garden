fn decode hex str -> arr byte = {
  var b = arr 1024 byte
  tests.quiccrypto.unhex hex b
  copy b[0..hex.len / 2]
}

fn dns = {
  use std.quic
  var id = arr 2 byte
  id[0] = 0x12
  id[1] = 0x34
  let q = quic.dns.question "Origin.test" id
  assert quic.x509.equal q (decode "123401000001000000000000066f726967696e04746573740000010001")
  var response = buffer 512 byte
  for b in q { push response b }
  response[2] = 0x81
  response[3] = 0x80
  response[7] = 2
  -- origin.test CNAME edge.test, followed by edge.test A 192.0.2.7.
  for b in decode "c00c000500010000001e00070465646765c013c029000100010000001e0004c0000207" { push response b }
  let result = try quic.dns.answer response q
  assert quic.x509.equal result (decode "c0000207")
  response[0] = 9
  if let _ = quic.dns.answer response q then panic "wrong transaction accepted"
  response[0] = id[0]
  response[30] = 29
  if let _ = quic.dns.answer response q then panic "name compression loop accepted"
}

fn main = {
  use std.http3
  dns ()
  let origin = try http3.base "https://origin.test:444/assets/v1/"
  assert origin.port == 444 && std.ap.equal origin.prefix "/assets/v1"
  if let _ = http3.base "https://origin.test/assets/../private" then panic "relative prefix accepted"
  if let clear = http3.qpack.huffman (decode "f1e3c2e5f23a6ba0ab90f4ff") then {
    assert std.ap.equal clear "www.example.com"
  } else panic "valid Huffman rejected"
  if let bad = http3.qpack.huffman (decode "ffffffff") then {
    print "invalid Huffman output " bad.len "\n"
    panic "EOS accepted"
  }
  assert http3.qpack.response (decode "0000d954023634") 64 false == 200
  assert http3.qpack.response (decode "0000d954023634") 63 false < 0
  assert http3.qpack.response (decode "0000d9ea") 64 false < 0
  assert http3.qpack.response (decode "0100d9") 64 false < 0
  assert http3.qpack.response (decode "0000d8") 64 false == 103
  assert !http3.qpack.fieldname "bad/name"
  assert http3.peer.settings (decode "01000700")
  assert !http3.peer.settings (decode "01000100")
  print "quichttp3: recursive DNS, origin paths, static QPACK, Huffman padding and SETTINGS matched\n"
}
