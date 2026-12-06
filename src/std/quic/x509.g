-- RFC 5280 certificate path validation for the Garden QUIC client.
-- Items are checked half-open ranges in the original DER. A failing cursor
-- stays failed. No length from a certificate is used for an allocation.
type Item = rec
  start int,
  data int,
  end int,
  tag int

type Cursor = rec pos int, end int, bad bool

-- Classical EC keys fit inline. For ML-DSA the validated offset addresses
-- the raw key in the leaf DER, which TLS retains in its transcript.
type Key = rec
  scheme u16,
  size int,
  bytes arr 97 byte,
  offset int

type Cert = rec
  valid bool,
  key Key,
  algorithm u16,
  tbs Item,
  sig Item,
  issuer Item,
  subject Item,
  spki Item,
  dns bool,
  criticalsan bool,
  ca bool,
  basic bool,
  ku bool,
  signing bool,
  certify bool,
  server bool,
  pathlen int,
  fromdate int,
  todate int

-- TLS 1.3 SignatureScheme values (RFC 8446 4.2.3). Each ECDSA scheme
-- pairs one curve with one hash, as the CA/Browser Forum Baseline
-- Requirements 7.1.3.2.2 require of certificate signatures too.

const ECDSA256 u16 = 0x0403
const ECDSA384 u16 = 0x0503
const ED25519 u16 = 0x0807
const MLDSA65 u16 = 0x0905
const BAD_DATE int = -70000000000

fn content v Item -> Cursor = Cursor { pos = v.data, end = v.end }
fn done c Cursor -> bool = !c.bad && c.pos == c.end

-- At most 16 KiB per certificate, so at most two length octets.
fn take der str, c ref Cursor, tag int -> Item = {
  let start = c.pos
  if !c.bad && c.end <= der.len && start >= 0 && start + 2 <= c.end then {
    let kind = int der[start]
    let lead = int der[start + 1]
    var length = lead
    var pos = start + 2
    if lead >= 128 then {
      let n = lead - 128
      if n == 0 || n > 2 || pos + n > c.end || der[pos] == 0 then {
        c.bad = true
        return Item { }
      }
      length = 0
      for i in 0..n { length = length * 256 + int der[pos + i] }
      if length < 128 then c.bad = true
      pos = pos + n
    }
    if !c.bad && (tag == -1 || kind == tag) && kind % 32 != 31 && length <= c.end - pos then {
      c.pos = pos + length
      return Item { start = start, data = pos, end = c.pos, tag = kind }
    }
  }
  c.bad = true
  Item { }
}

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- The expected OIDs are short, fixed hex literals for their DER content.
fn digit c byte -> byte = if c <= 57 then c - 48 else c - 87

fn oid der str, o Item, hex str -> bool = {
  if o.tag != 6 || 2 * (o.end - o.data) != hex.len then return false
  for i in 0..o.end - o.data {
    if der[o.data + i] != digit hex[i * 2] << 4 | digit hex[i * 2 + 1] then return false
  }
  true
}

fn signaturealgorithm der str, seq Item -> u16 = {
  var c = content seq
  let id = take der c 6
  if !done c then return 0
  if oid der id "2a8648ce3d040302" then return ECDSA256
  if oid der id "2a8648ce3d040303" then return ECDSA384
  if oid der id "2b6570" then return ED25519
  if oid der id "608648016503040312" then return MLDSA65
  0
}

fn publickey der str, spki Item -> Key = {
  var k = Key { }
  var c = content spki
  var alg = content (take der c 48)
  let id = take der alg 6
  if oid der id "2a8648ce3d0201" then {
    let curve = take der alg 6
    if oid der curve "2a8648ce3d030107" then {
      k.scheme = ECDSA256
      k.size = 65
    } else if oid der curve "2b81040022" then {
      k.scheme = ECDSA384
      k.size = 97
    } else return k
  } else if oid der id "2b6570" then {
    k.scheme = ED25519
    k.size = 32
  } else if oid der id "608648016503040312" then {
    k.scheme = MLDSA65
    k.size = mldsa.PublicBytes
  } else return k
  let bits = take der c 3
  if !done c || !done alg || bits.end - bits.data != 1 + k.size || der[bits.data] != 0 then return Key { }
  if (k.scheme == ECDSA256 || k.scheme == ECDSA384) && der[bits.data + 1] != 4 then return Key { }
  if k.scheme == MLDSA65 then k.offset = bits.data + 1 else {
    for i in 0..k.size { k.bytes[i] = der[bits.data + i + 1] }
  }
  k
}

-- The profile stores a suite tag and SHA-512 of the complete RFC 9881 SPKI.
const PIN_TAG str = "GRDNPIN1"

fn mldsapin anchor str -> bool = anchor.len == PIN_TAG.len + 64 && equal anchor[0..PIN_TAG.len] PIN_TAG

fn fingerprint spki str -> arr 64 byte = {
  var hash = sha512.start ()
  sha512.update hash spki
  sha512.finish hash
}

fn decimal der str, pos int, n int -> int = {
  var value = 0
  for i in 0..n {
    let b = der[pos + i]
    if b < 48 || b > 57 then return -1
    value = value * 10 + int (b - 48)
  }
  value
}

fn date der str, t Item -> int = {
  let size = t.end - t.data
  let utc = t.tag == 23 && size == 13
  if !utc && !(t.tag == 24 && size == 15) then return BAD_DATE
  if der[t.end - 1] != 90 then return BAD_DATE
  let width = if utc then 2 else 4
  var year = decimal der t.data width
  if year < 0 then return BAD_DATE
  if utc then year = year + (if year < 50 then 2000 else 1900)
  let start = t.data + width
  let month = decimal der start 2
  let day = decimal der (start + 2) 2
  let hour = decimal der (start + 4) 2
  let minute = decimal der (start + 6) 2
  let sec = decimal der (start + 8) 2
  let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
  let days = if month == 2 then if leap then 29 else 28 else if month == 4 || month == 6 || month == 9 || month == 11 then 30 else 31
  if year < 1 || month < 1 || month > 12 || day < 1 || day > days || hour < 0 || hour > 23 || minute < 0 || minute > 59 || sec < 0 || sec > 59 then return BAD_DATE
  let y = year - (if month <= 2 then 1 else 0)
  let m = month + (if month <= 2 then 9 else -3)
  let doy = (153 * m + 2) / 5 + day - 1
  let ordinal = 365 * y + y / 4 - y / 100 + y / 400 + doy - 719468
  ((ordinal * 24 + hour) * 60 + minute) * 60 + sec
}

fn lower b byte -> byte = if b >= 65 && b <= 90 then b + 32 else b

fn dnsname s str -> bool = {
  if s.len == 0 || s.len > 253 then return false
  var length = 0
  for i in 0..s.len {
    let c = lower s[i]
    if c == 46 then {
      if length == 0 || s[i - 1] == 45 then return false
      length = 0
    } else {
      if !(c >= 97 && c <= 122) && !(c >= 48 && c <= 57) && !(c == 45 && length > 0) then return false
      length = length + 1
      if length > 63 then return false
    }
  }
  length > 0 && s[s.len - 1] != 45
}

fn matches offered str, host str -> bool = {
  var start = 0
  var pos = 0
  if offered.len > 2 && offered[0] == 42 && offered[1] == 46 then {
    start = 2
    while pos < host.len && host[pos] != 46 { pos = pos + 1 }
    pos = pos + 1
  }
  if pos > host.len || offered.len - start != host.len - pos || !dnsname offered[start..offered.len] then return false
  for i in 0..offered.len - start {
    if lower offered[start + i] != lower host[pos + i] then return false
  }
  true
}

-- A chain here has at most four intermediates. Larger canonical
-- pathLenConstraints are equivalent for all supported paths.
fn basicconstraints der str, c ref Cursor, cert ref Cert -> bool = {
  cert.basic = true
  var seq = content (take der c 48)
  if seq.pos < seq.end && der[seq.pos] == 1 then {
    let b = take der seq 1
    if b.end - b.data != 1 || der[b.data] != 255 then return false
    cert.ca = true
  }
  if seq.pos < seq.end then {
    let n = take der seq 2
    if !cert.ca || n.end == n.data || der[n.data] >= 128 || n.end - n.data > 1 && der[n.data] == 0 && der[n.data + 1] < 128 then return false
    cert.pathlen = if n.end - n.data > 1 then 255 else int der[n.data]
  }
  done seq
}

fn keyusage der str, c ref Cursor, cert ref Cert -> bool = {
  let bits = take der c 3
  let n = bits.end - bits.data
  if n < 2 || n > 3 then return false
  let unused = der[bits.data]
  if unused > 7 || n == 3 && unused != 7 || der[bits.end - 1] == 0 || der[bits.end - 1] & (1 << unused) - 1 != 0 then return false
  cert.ku = true
  cert.signing = der[bits.data + 1] & 128 != 0
  cert.certify = der[bits.data + 1] & 4 != 0
  true
}

-- Name and policy constraints restrict descendants. Until implemented
-- their presence rejects the path, irrespective of criticality.
fn extensions der str, outer Item, host str, cert ref Cert -> bool = {
  var explicit = content outer
  var seq = content (take der explicit 48)
  if !done explicit || seq.pos == seq.end then return false
  var prior = arr 32 Item
  var count = 0
  while seq.pos < seq.end {
    if count == 32 then return false
    var ext = content (take der seq 48)
    let id = take der ext 6
    if seq.bad || ext.bad then return false
    for i in 0..count {
      if equal der[id.data..id.end] der[prior[i].data..prior[i].end] then return false
    }
    prior[count] = id
    count = count + 1
    var critical = false
    if ext.pos < ext.end && der[ext.pos] == 1 then {
      let b = take der ext 1
      if b.end - b.data != 1 || der[b.data] != 255 then return false
      critical = true
    }
    let value = take der ext 4
    if !done ext then return false
    var v = content value
    if oid der id "551d13" then {
      if !basicconstraints der v cert then return false
    } else if oid der id "551d0f" then {
      if !keyusage der v cert then return false
    } else if oid der id "551d25" then {
      var purposes = content (take der v 48)
      cert.server = false
      while purposes.pos < purposes.end {
        let usage = take der purposes 6
        if purposes.bad then return false
        if oid der usage "2b06010505070301" || oid der usage "551d2500" then cert.server = true
      }
    } else if oid der id "551d11" then {
      cert.criticalsan = critical
      var names = content (take der v 48)
      if names.pos == names.end then return false
      while names.pos < names.end {
        let name = take der names (-1)
        if names.bad then return false
        if name.tag == 130 then {
          if matches der[name.data..name.end] host then cert.dns = true
        } else if critical then return false
      }
    } else {
      if critical || oid der id "551d1e" || oid der id "551d24" || oid der id "551d21" || oid der id "551d36" then return false
      v.pos = v.end
    }
    if !done v then return false
  }
  done seq
}

fn parse der str, host str -> Cert = {
  var cert = Cert { server = true, pathlen = 255 }
  if der.len > 16384 then return cert
  var top = Cursor { end = der.len }
  var body = content (take der top 48)
  if !done top then return cert
  cert.tbs = take der body 48
  let alg = take der body 48
  cert.algorithm = signaturealgorithm der alg
  cert.sig = take der body 3
  if !done body || cert.algorithm == 0 || cert.sig.end - cert.sig.data <= 1 || der[cert.sig.data] != 0 then return cert
  var c = content cert.tbs
  var v = content (take der c 160)
  let version = take der v 2
  if !done v || version.end - version.data != 1 || der[version.data] != 2 then return cert
  let serial = take der c 2
  if serial.end == serial.data || serial.end - serial.data > 20 || der[serial.data] >= 128 || der[serial.data] == 0 && (serial.end - serial.data == 1 || der[serial.data + 1] < 128) then return cert
  let inner = take der c 48
  if !equal der[alg.start..alg.end] der[inner.start..inner.end] then return cert
  cert.issuer = take der c 48
  var lifetime = content (take der c 48)
  cert.fromdate = date der (take der lifetime (-1))
  cert.todate = date der (take der lifetime (-1))
  if !done lifetime || cert.fromdate == BAD_DATE || cert.todate == BAD_DATE then return cert
  cert.subject = take der c 48
  cert.spki = take der c 48
  cert.key = publickey der cert.spki
  if cert.key.size == 0 then return cert
  if c.pos < c.end then {
    let ext = take der c 163
    if !extensions der ext host cert then return cert
  }
  if cert.subject.end == cert.subject.data && !cert.criticalsan then return cert
  cert.valid = done c
  cert
}

fn verify key ref Key, algorithm u16, message str, signature str -> bool = {
  if algorithm != key.scheme then return false
  if algorithm == ECDSA256 && key.size == 65 then return p256.verify key.bytes[0..65] message signature
  if algorithm == ECDSA384 && key.size == 97 then return p384.verify key.bytes[0..97] message signature
  if algorithm == ED25519 && key.size == 32 then return ed25519.verify key.bytes[0..32] message signature
  false
}

fn live cert ref Cert, now int -> bool = cert.valid && cert.server && cert.fromdate <= now && now <= cert.todate

fn signedby der str, cert ref Cert, issuerraw str, issuer ref Cert, depth int, now int -> bool = {
  if !live issuer now || !issuer.basic || !issuer.ca || issuer.pathlen < depth || issuer.ku && !issuer.certify then return false
  if !equal der[cert.issuer.start..cert.issuer.end] issuerraw[issuer.subject.start..issuer.subject.end] then return false
  verify issuer.key cert.algorithm der[cert.tbs.start..cert.tbs.end] der[cert.sig.data + 1..cert.sig.end]
}

-- Remaining certificate_list entries, in TLS 1.3 wire format (RFC 8446
-- 4.4.2). The client requests no entry extensions. A sent copy of the
-- trust anchor is optional. A CA path must end at the supplied anchor.
-- TLS permits additional cross-signatures after a verified local anchor.
-- An exact local TLS pin can be self-signed with the CA bit set
-- (OpenSSL's default). It still needs a valid server identity,
-- allowed signing/EKU usage, validity interval and CertificateVerify.
-- The leaf is the trust anchor. Bound and frame each additional
-- CertificateEntry without extending trust to a presented issuer.
-- The peer can append a cross-signed certificate above our chosen
-- anchor. Finish the verified path before examining that extra chain.
fn chain leaf str, entries str, anchor str, host str, now int, alert ref int, expiry ref int -> opt Key = {
  alert = 42
  if !dnsname host || entries.len > 65536 then return None
  var current = parse leaf host
  if current.valid && (now < current.fromdate || now > current.todate) then {
    alert = 45
    return None
  }
  var pin = equal leaf anchor
  if mldsapin anchor then {
    if !current.valid || current.key.scheme != MLDSA65 then return None
    if !equal (fingerprint leaf[current.spki.start..current.spki.end]) anchor[PIN_TAG.len..anchor.len] then return None
    pin = true
  } else if current.key.scheme == MLDSA65 then return None
  if !live current now || current.ca && !pin || !current.dns || current.ku && !current.signing then return None
  let key = current.key
  expiry = current.todate
  var trusted = parse anchor host
  var previousstart = 0
  var previousend = 0
  var pos = 0
  var depth = 0
  loop {
    if !pin && depth <= 4 then {
      let der = if depth == 0 then leaf else entries[previousstart..previousend]
      if signedby der current anchor trusted depth now then {
        pin = true
        if trusted.todate < copy expiry then expiry = trusted.todate
      }
    }
    if pos == entries.len then break
    if entries.len - pos < 5 || depth >= 5 then return None
    let n = int entries[pos] * 65536 + int entries[pos + 1] * 256 + int entries[pos + 2]
    pos = pos + 3
    if n > entries.len - pos - 2 || n == 0 || entries[pos + n] != 0 || entries[pos + n + 1] != 0 then return None
    let start = pos
    let der = entries[start..start + n]
    pos = start + n + 2
    if pin then {
      var envelope = Cursor { end = der.len }
      take der envelope 48
      if !done envelope then return None
      depth = depth + 1
      continue
    }
    var issuer = parse der host
    if issuer.valid && (now < issuer.fromdate || now > issuer.todate) then {
      alert = 45
      return None
    }
    if depth == 0 then {
      if !signedby leaf current der issuer depth now then return None
    } else if !signedby entries[previousstart..previousend] current der issuer depth now then return None
    previousstart = start
    previousend = start + n
    if issuer.todate < copy expiry then expiry = issuer.todate
    current = issuer
    depth = depth + 1
  }
  if pin then return Some key
  alert = if trusted.valid && (now < trusted.fromdate || now > trusted.todate) then 45 else 48
  None
}

fn authenticate leaf str, anchor str, dns str, now int -> opt Key = {
  var alert = 0
  var expiry = 0
  chain leaf "" anchor dns now alert expiry
}
