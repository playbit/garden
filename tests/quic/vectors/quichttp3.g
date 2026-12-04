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

-- Append the declared additional records to a response with one authority SOA.
fn dnsadditional base str, extra str, count byte -> buffer 128 byte = {
  var reply = buffer 128 byte
  for b in base { push reply b }
  reply[11] = count
  for b in extra { push reply b }
  reply
}

fn dnsnodata = {
  use std.quic.dns
  let q = dns.question "origin.test" (arr 2 byte) true
  var reply = buffer 128 byte
  for b in q[0..q.len - dns.OPT_SIZE] { push reply b }
  reply[2] = 0x81
  reply[3] = 0x80
  reply[9] = 1
  reply[11] = 0
  let authority = reply.len
  -- TEST. IN SOA ns.test. admin.test. followed by the five SOA integers.
  for b in decode "045445535400000600010000003c0021" { push reply b }
  let data = reply.len
  for b in decode "026e73c0130561646d696ec0130000000100000002000000030000000400000005" { push reply b }
  var ip = arr 4 byte
  assert dns.answer reply q ip == dns.Failed
  reply[authority + 1] = 66 -- unrelated zone BEST.
  assert dns.answer reply q ip == dns.Ignore
  reply[authority + 1] = 84
  reply[authority + 9] = 3 -- wrong class
  assert dns.answer reply q ip == dns.Ignore
  reply[authority + 9] = 1
  reply[data + 5] = 64 -- invalid RNAME
  assert dns.answer reply q ip == dns.Ignore
  reply[data + 5] = 5
  reply[data - 1] = 32 -- record fits but the final SOA integer is short
  assert dns.answer reply[0..reply.len - 1] q ip == dns.Ignore
  reply[data - 1] = 33
  reply[9] = 0
  reply[11] = 1 -- additional SOA cannot establish NODATA
  assert dns.answer reply q ip == dns.Ignore
  reply[9] = 1
  assert dns.answer reply q ip == dns.Ignore -- missing additional record
  let opt = q[q.len - dns.OPT_SIZE..q.len]
  let opted = dnsadditional reply opt 1
  assert dns.answer opted q ip == dns.Failed
  let plain = dns.question "origin.test" (arr 2 byte) false
  assert dns.answer opted plain ip == dns.Ignore
  assert dns.answer (dnsadditional opted opt 2) q ip == dns.Ignore
  let named = decode "c00c002904d0000000000000"
  assert dns.answer (dnsadditional reply named 1) q ip == dns.Ignore
  var misplaced = opted
  misplaced[9] = 2
  misplaced[11] = 0
  assert dns.answer misplaced q ip == dns.Ignore

  -- Two length-delimited options, one with data and one empty.
  var options = decode "00002904d000000000000bfdfd0003616263fdfe0000"
  assert dns.answer (dnsadditional reply options 1) q ip == dns.Failed
  options[5] = 1 -- extended RCODE, e.g. BADVERS
  assert dns.answer (dnsadditional reply options 1) q ip == dns.Ignore
  options[5] = 0
  options[6] = 1 -- Garden handles EDNS(0)
  assert dns.answer (dnsadditional reply options 1) q ip == dns.Ignore
  options[6] = 0
  options[14] = 8 -- option data exceeds the remaining RDATA
  assert dns.answer (dnsadditional reply options 1) q ip == dns.Ignore
  options[14] = 3
  options[10] = 10 -- last option has only three header bytes
  assert dns.answer (dnsadditional reply options[0..options.len - 1] 1) q ip == dns.Ignore
}

-- A and a share their negative reply. The blob origin z can proceed immediately.
fn concurrentdns negative str = {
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
  let deadline = lookup.expires
  let referral = decode "010035000000000000008180000100000001000001610000010001c00c000200010000003c0002c00c"
  sys.quic.incoming lookup connections referral
  sys.quic.incoming lookup connections negative[0..negative.len - 1]
  assert lookup.count == 3 && lookup.expires == deadline
  sys.quic.incoming lookup connections negative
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

fn cnamenodata = {
  use std.quic.dns
  let query = dns.question "a" (arr 2 byte) true
  var packet = buffer 128 byte
  for b in decode "010035000000000000008180000100020001000001610000010001" { push packet b }
  -- a -> b -> ip6.z, with the second CNAME first on the wire.
  for b in decode "016200000500010000003c000703697036017a00c00c000500010000003c0003016200" { push packet b }
  let alias = packet.len - 2
  let authority = packet.len
  for b in decode "017a00000600010000003c001600000000000100000002000000030000000400000005" { push packet b }
  var ip = arr 4 byte
  packet[authority + 1] = 97
  assert dns.answer packet[8..packet.len] query ip == dns.Ignore
  packet[authority + 1] = 122
  packet[alias] = 97
  assert dns.answer packet[8..packet.len] query ip == dns.Ignore
  packet[alias] = 98
  concurrentdns packet
}

fn main = {
  use std.http3
  dns ()
  dnsfallback ()
  dnsnodata ()
  cnamenodata ()
  concurrentdns (decode "010035000000000000008183000100000000000001610000010001")
  concurrentdns (decode "010035000000000000008180000100000001000001610000010001c00c000600010000003c0018c00cc00c0000000100000002000000030000000400000005")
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
  assert http3.qpack.response (decode "0001d9") 64 false == 200
  assert http3.qpack.response (decode "007f80ffffffffffffff3fd9") 64 false == 200
  assert http3.qpack.response (decode "007f81ffffffffffffff3fd9") 64 false < 0
  assert http3.qpack.response (decode "0080d9") 64 false < 0
  assert http3.qpack.response (decode "0000d8") 64 false == 103
  assert !http3.qpack.fieldname "bad/name"
  assert http3.peer.settings (decode "01000700")
  assert !http3.peer.settings (decode "01000100")
  print "quichttp3: recursive DNS, origin paths, static QPACK, Huffman padding and SETTINGS matched\n"
}
