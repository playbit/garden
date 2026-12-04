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
  let q = quic.dns.question "Origin.test" id true
  assert quic.x509.equal q (decode "123401000001000000000001066f726967696e0474657374000001000100002904d0000000000000")
  let end = q.len - 11
  var response = buffer 512 byte
  for b in q[0..end] { push response b }
  response[2] = 0x81
  response[3] = 0x80
  response[7] = 2
  response[11] = 0
  -- origin.test CNAME edge.test, followed by edge.test A 192.0.2.7.
  for b in decode "c00c000500010000001e00070465646765c013c029000100010000001e0004c0000207" { push response b }
  var ip = arr 4 byte
  assert quic.dns.answer response q ip == quic.dns.Resolved
  assert quic.x509.equal ip (decode "c0000207")
  response[0] = 9
  assert quic.dns.answer response q ip == quic.dns.Ignore
  response[0] = id[0]
  response[30] = 29
  assert quic.dns.answer response q ip == quic.dns.Ignore

  -- The longest QNAME fits beside OPT. Use it as a CNAME target and as
  -- the uncompressed owner of the final A in a 576-byte EDNS response.
  var longname = buffer 253 byte
  for i in 0..4 {
    if i > 0 then push longname 46
    let length = if i == 3 then 61 else 63
    for _ in 0..length { push longname 97 }
  }
  let longquery = quic.dns.question longname id true
  assert longquery.len == 282
  let alias = longquery[12..267]
  var large = buffer 1233 byte
  for b in response[0..end] { push large b }
  large[11] = 1
  for b in decode "c00c000500010000001e00ff" { push large b }
  for b in alias { push large b }
  for b in alias { push large b }
  for b in decode "000100010000001e0004c0000208" { push large b }
  for b in q[end..q.len] { push large b }
  assert large.len == 576
  assert quic.dns.answer large q ip == quic.dns.Resolved
  assert quic.x509.equal ip (decode "c0000208")
  while large.len < 1233 { push large 0 }
  assert quic.dns.answer large q ip == quic.dns.Ignore

  response[2] = 0x83
  response[7] = 0
  assert quic.dns.answer response[0..end] q ip == quic.dns.Failed
  response[13] = 98
  assert quic.dns.answer response[0..end] q ip == quic.dns.Ignore

  response[2] = 0x81
  response[3] = 0x83
  assert quic.dns.answer response[0..end] q ip == quic.dns.Ignore
  response[13] = 111
  response[9] = 1
  assert quic.dns.answer response[0..end] q ip == quic.dns.Ignore
  response[9] = 0
  assert quic.dns.answer response[0..end] q ip == quic.dns.Failed
}

fn dnsfallback = {
  use std.quic.dns
  var id = arr 2 byte
  id[0] = 0x12
  id[1] = 0x34
  let q = dns.question "Origin.test" id true
  var ip = arr 4 byte
  let header = decode "123481010000000000000000"
  assert dns.answer header q ip == dns.RetryPlain
  var formerr = decode "123481010001000000000000066f726967696e04746573740000010001"
  assert dns.answer formerr q ip == dns.RetryPlain
  formerr[13] = 98
  assert dns.answer formerr q ip == dns.Ignore
  formerr[13] = 111
  var withopt = buffer 128 byte
  for b in formerr { push withopt b }
  withopt[11] = 1
  for b in q[q.len - dns.OPT_SIZE..q.len] { push withopt b }
  assert dns.answer withopt q ip == dns.Failed

  id[1] = 0x56
  let plain = dns.question "Origin.test" id false
  assert std.ap.equal plain (decode "125601000001000000000000066f726967696e04746573740000010001")
  assert dns.answer formerr plain ip == dns.Ignore
  formerr[1] = id[1]
  assert dns.answer formerr plain ip == dns.Failed
  var good = buffer 128 byte
  for b in formerr { push good b }
  good[3] = 0x80
  good[7] = 1
  for b in decode "c00c000100010000001e0004c0000207" { push good b }
  assert dns.answer good plain ip == dns.Resolved && std.ap.equal ip (decode "c0000207")
}

-- A and a share their NXDOMAIN. The blob origin z can proceed immediately.
fn concurrentdns = {
  let replies, results = channel std.quic.ConnOffer 3
  -- Start with the route question outstanding on the UDP device.
  var lookup = sys.quic.Lookup { expires = monotime () + 5sec }
  push lookup.name 65
  lookup.query = std.quic.dns.question lookup.name (arr 2 byte) true
  sys.quic.resolver = std.quic.device.Address { port = 53 }
  var connections = arr 4 sys.quic.Connection
  for i in 0..3 {
    var req = std.quic.Request { head = std.quic.Header { op = std.quic.Connect }, port = u16 (443 + i), namesize = 1, alpnsize = 1, casize = 1, reply = clone replies }
    req.body[0] = if i == 0 then 65 else if i == 1 then 122 else 97
    req.body[1] = 98
    req.body[2] = 99
    sys.quic.dial lookup connections req
  }
  assert lookup.count == 3
  -- A UDP datagram from the resolver containing the matching negative reply.
  let nxdomain = decode "010035000000000000008183000100000000000001610000010001"
  sys.quic.incoming lookup connections nxdomain
  assert lookup.count == 1 && lookup.expires == 0
  for _ in 0..2 {
    let reply = try recv results
    assert reply.head.status == std.quic.Lost
  }
  select {
    recv results _ => panic "different hostname received the first answer"
    default => {}
  }
  if let pending = lookup.requests[0] then {
    assert pending.namesize == 1 && pending.body[0] == 122
    push lookup.name pending.body[0]
    lookup.requests[0] = Some pending
  } else panic "lost the other hostname"
  sys.quic.dnsfinish lookup connections (arr 4 byte)
  let reply = try recv results
  assert reply.head.status == std.quic.Lost && lookup.count == 0
}

fn main = {
  use std.http3
  dns ()
  dnsfallback ()
  concurrentdns ()
  let origin = try http3.base "https://origin.test:444/assets/v1/"
  assert origin.port == 444 && std.ap.equal origin.prefix "/assets/v1"
  if let _ = http3.base "https://origin.test/assets/../private" then panic "relative prefix accepted"
  if let _ = http3.base "https://127.0.0.1" then panic "IPv4 read origin accepted"
  if let _ = http3.base "https://0177.1" then panic "short octal IPv4 read origin accepted"
  if let _ = http3.base "https://2130706433" then panic "integer IPv4 read origin accepted"
  if let _ = http3.base "https://origin.0XFe" then panic "numeric final label accepted"
  if let _ = http3.base "https://0x" then panic "bare IPv4 hex prefix accepted"
  if let _ = http3.base "https://[::1]" then panic "IPv6 read origin accepted"
  let _ = try http3.base "https://127.0.0.1.test"
  let _ = try http3.base "https://0xbox"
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
