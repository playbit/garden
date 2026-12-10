-- RFC 8446 TLS 1.3 and RFC 9001 CRYPTO streams for an authenticated QUIC
-- v1 client. Each encryption level has its own offset space. The TLS
-- transcript includes complete messages in handshake order exactly once.
type PeerID = rec
  valid bool,
  seq int,
  size int,
  bytes arr 20 byte,
  token arr 16 byte

type Params = rec
  bidilocal int,
  bidiremote int,
  data int,
  streams int,
  unidata int,
  unistreams int,
  activeids int,
  idlems int,
  maxackdelayms int,
  ackdelayexponent int,
  preferred PeerID,
  hastoken bool,
  token arr 16 byte

-- Even successive tickets must return to certificate authentication within ten minutes.
const MAX_RESUMPTION_LIFETIME int = 600

-- A single-use TLS ticket, bound to the original certificate path and
-- application protocol. The transport copies this only within the live cell.
type Ticket = rec
  size int,
  bytes arr 512 byte,
  psk arr 32 byte,
  ageadd int,
  received int,
  issued int,
  validuntil int,
  authuntil int,
  authdeadline int,
  scope arr 32 byte,
  group int,
  early bool,
  params Params

-- Initial and Handshake CRYPTO reassembly are bounded at 8 and 64 KiB.
-- Each flight sends only its encoded messages. The hybrid server share is 1,120 bytes.
type State = rec
  hsready bool,
  verified bool,
  failed bool,
  failedverify bool,
  error int,
  phase int,
  params Params,
  remembered Params,
  newticket Ticket,
  scope arr 32 byte,
  offered bool,
  resumed bool,
  earlyoffered bool,
  earlyaccepted bool,
  earlywrite crypto.Keys,
  psk arr 32 byte,
  resmaster arr 32 byte,
  authfrom int,
  authuntil int,
  authdeadline int,
  hsread crypto.Keys,
  hswrite crypto.Keys,
  app keys.State,
  requested bool,
  clientflight arr 44 byte,
  clientsize int,
  secrets tls.Secrets,
  key x509.Key,
  ephemeral tls.Ephemeral,
  group int,
  ca arr 3972 byte,
  casize int,
  pqpin bool,
  host arr 253 byte,
  hostsize int,
  alpn arr 63 byte,
  alpnsize int,
  original arr 20 byte,
  originalsize int,
  retried bool,
  retrysize int,
  retryid arr 20 byte,
  initial arr 8192 byte,
  iseen arr 1024 byte,
  iready int,
  iend int,
  iused int,
  flight arr 65536 byte,
  fseen arr 8192 byte,
  fready int,
  fend int,
  fused int,
  tickets arr 8192 byte,
  tseen arr 1024 byte,
  tbase int,
  tready int,
  tused int,
  transcript arr 73728 byte,
  used int

fn begin s ref State, random str, scalar str, otherseed str, name str, alpn str, ca str, transport str, originaldcid str, cached ref Ticket, wall int, now int, early bool -> arr byte = {
  s = State { }
  s.ephemeral.hybrid = tls.requireshybrid alpn
  if random.len != 32 || scalar.len != 32 || otherseed.len != (if s.ephemeral.hybrid then 64 else 32) || !x509.dnsname name || alpn.len < 1 || alpn.len > 63 || ca.len < 1 || ca.len > 3972 || transport.len > 512 || originaldcid.len < 8 || originaldcid.len > 20 then {
    s.failed = true
    return copy ""
  }
  var base = arr 32 byte
  base[0] = 9
  var share = arr 32 byte
  if !x25519.agree scalar base share then {
    s.failed = true
    return copy ""
  }
  var other = arr 1184 byte
  let othersize = if s.ephemeral.hybrid then 1184 else 65
  if s.ephemeral.hybrid then {
    if !mlkem.generate otherseed s.ephemeral.kem other then {
      s.failed = true
      return copy ""
    }
  } else {
    if let pub = p256dh.share otherseed then {
      for i in 0..65 { other[i] = pub[i] }
      for i in 0..32 { s.ephemeral.pscalar[i] = otherseed[i] }
    } else {
      s.failed = true
      return copy ""
    }
  }
  for i in 0..32 { s.ephemeral.xscalar[i] = scalar[i] }
  for i in 0..ca.len { s.ca[i] = ca[i] }
  s.casize = ca.len
  s.pqpin = x509.mldsapin ca
  for i in 0..name.len { s.host[i] = name[i] }
  s.hostsize = name.len
  for i in 0..alpn.len { s.alpn[i] = alpn[i] }
  s.alpnsize = alpn.len
  for i in 0..originaldcid.len { s.original[i] = originaldcid[i] }
  s.originalsize = originaldcid.len
  s.phase = 1
  var context = arr 96 byte
  var p = 0
  tls.append context p (sha256 name)
  tls.append context p (sha256 alpn)
  tls.append context p (sha256 ca)
  s.scope = sha256 context
  let elapsed = now - cached.received
  var size = 0
  var age = 0
  let groupok = !s.ephemeral.hybrid || cached.group == tls.X25519MLKEM768
  if groupok && cached.size > 0 && cached.size <= cached.bytes.len && elapsed >= 0 && elapsed / 1000000000 < cached.validuntil - cached.issued && wall >= cached.issued && wall < cached.validuntil && wall < cached.authuntil && now < cached.authdeadline && x509.equal cached.scope s.scope then {
    size = cached.size
    age = (elapsed / 1000000 + cached.ageadd) % 4294967296
    s.offered = true
    s.psk = cached.psk
    s.remembered = cached.params
    s.earlyoffered = early && cached.early
    s.authfrom = cached.issued
    s.authuntil = cached.authuntil
    s.authdeadline = cached.authdeadline
  }
  let client = tls.hello random share other[0..othersize] name alpn transport cached.bytes[0..size] age s.psk s.earlyoffered s.pqpin
  if s.earlyoffered then {
    let secret = crypto.hmac (arr 32 byte) s.psk
    s.earlywrite = crypto.traffic (crypto.expand secret "c e traffic" (sha256 client) 32)
  }
  for i in 0..client.len { s.transcript[i] = client[i] }
  s.used = client.len
  client
}

fn insert bytes view byte, seen view byte, contiguous ref int, offset int, data str -> int = {
  if offset < 0 || offset > bytes.len - data.len then return errors.CRYPTO_BUFFER_EXCEEDED
  for i in 0..data.len {
    let pos = offset + i
    let bit = byte 1 << byte (pos % 8)
    if seen[pos / 8] & bit != 0 && bytes[pos] != data[i] then return errors.PROTOCOL_VIOLATION
    bytes[pos] = data[i]
    seen[pos / 8] = seen[pos / 8] | bit
  }
  var pos = copy contiguous
  while pos < bytes.len && seen[pos / 8] & byte 1 << byte (pos % 8) != 0 { pos = pos + 1 }
  contiguous = pos
  0
}

fn refused s ref State, code int -> bool = {
  s.error = code
  false
}

fn record s ref State, bytes str -> bool = {
  if bytes.len > s.transcript.len - s.used then return refused s errors.CRYPTO_BUFFER_EXCEEDED
  for i in 0..bytes.len { s.transcript[s.used + i] = bytes[i] }
  s.used = s.used + bytes.len
  true
}

-- Keep sequence 1 even when staying on the original server address.
fn transportparams s ref State, data str, peerscid str -> bool = {
  var p = 0
  var seen = arr 17 bool
  var source = false
  var original = false
  var retryseen = false
  var out = Params { maxackdelayms = 25, ackdelayexponent = 3, activeids = 2 }
  while p < data.len {
    let kind = packet.number data p
    let n = packet.number data p
    if p < 0 || n > data.len - p then return false
    let b = data[p..p + n]
    p = p + n
    if kind >= seen.len then continue
    if seen[kind] then return false
    seen[kind] = true
    match kind {
      0 => {
        if !x509.equal b s.original[0..s.originalsize] then return false
        original = true
      }
      15 => {
        if !x509.equal b peerscid then return false
        source = true
      }
      16 => {
        if !s.retried || !x509.equal b s.retryid[0..s.retrysize] then return false
        retryseen = true
      }
      2 => {
        if n != 16 then return false
        for i in 0..16 { out.token[i] = b[i] }
        out.hastoken = true
      }
      12 => { if n != 0 then return false }
      13 => {
        if peerscid.len == 0 || n < 42 || b[24] == 0 || b[24] > 20 || n != 41 + int b[24] then return false
        let size = int b[24]
        if x509.equal b[25..25 + size] peerscid then return false
        out.preferred = PeerID { valid = true, seq = 1, size = size }
        for i in 0..size { out.preferred.bytes[i] = b[25 + i] }
        for i in 0..16 { out.preferred.token[i] = b[25 + size + i] }
      }
      _ => if kind <= 14 then {
        var pos = 0
        let v = packet.number b pos
        if pos < 0 || pos != n then return false
        if kind == 1 then out.idlems = v
        if kind == 3 && v < 1200 then return false
        if kind == 4 then out.data = v
        if kind == 5 then out.bidilocal = v
        if kind == 6 then out.bidiremote = v
        if (kind == 8 || kind == 9) && v > 0x1000000000000000 then return false
        if kind == 7 then out.unidata = v
        if kind == 8 then out.streams = v
        if kind == 9 then out.unistreams = v
        if kind == 10 then {
          if v > 20 then return false
          out.ackdelayexponent = v
        }
        if kind == 11 then {
          if v >= 16384 then return false
          out.maxackdelayms = v
        }
        if kind == 14 then {
          if v < 2 then return false
          out.activeids = v
        }
      }
    }
  }
  if !source || !original || retryseen != s.retried then return false
  s.params = out
  true
}

-- RFC 9000 7.4.1: session-specific connection IDs, reset tokens and
-- ACK parameters are never carried forward. Accepted 0-RTT cannot
-- reduce any of the limits the client was permitted to use.
fn extensions s ref State, body str, peerscid str -> bool = {
  var p = 0
  let size = tls.take body p 2
  if p < 0 || size != body.len - p then return refused s (errors.alert 50)
  var name = false
  var groups = false
  var alpn = false
  var tp = false
  while p < body.len {
    let id = tls.take body p 2
    let n = tls.take body p 2
    if p < 0 || n > body.len - p then return refused s (errors.alert 50)
    let der = body[p..p + n]
    p = p + n
    if id == 0 && !name && n == 0 then {
      name = true
    } else if id == 10 && !groups && n >= 4 then {
      var j = 0
      let length = tls.take der j 2
      if length != n - 2 || length % 2 != 0 then return refused s (errors.alert 50)
      groups = true
    } else if id == 16 && !alpn then {
      var j = 0
      let list = tls.take der j 2
      let length = tls.take der j 1
      if j < 0 || list != n - 2 || length != n - 3 || !x509.equal der[3..n] s.alpn[0..s.alpnsize] then {
        s.failedverify = true
        return refused s (errors.alert 120)
      }
      alpn = true
    } else if id == 57 && !tp then {
      if !transportparams s der peerscid then return refused s errors.TRANSPORT_PARAMETER
      tp = true
    } else if id == 42 && s.earlyoffered && s.resumed && n == 0 && !s.earlyaccepted then {
      s.earlyaccepted = true
    } else {
      if id != 0 && id != 10 && id != 16 && id != 57 then return refused s (errors.alert 110)
      return refused s (errors.alert 47)
    }
  }
  if !alpn then {
    s.failedverify = true
    return refused s (errors.alert 120)
  }
  if !tp then return refused s (errors.alert 109)
  if s.earlyaccepted && (s.params.data < s.remembered.data || s.params.bidilocal < s.remembered.bidilocal || s.params.bidiremote < s.remembered.bidiremote || s.params.streams < s.remembered.streams || s.params.unidata < s.remembered.unidata || s.params.unistreams < s.remembered.unistreams || s.params.activeids < s.remembered.activeids) then return refused s errors.PROTOCOL_VIOLATION
  true
}

-- RFC 9846 section 4.4.2. With no client identity, only the request
-- context and mandatory signature list affect the anonymous response.
fn certrequest s ref State, body str -> bool = {
  var p = 0
  let context = tls.take body p 1
  if p < 0 || context > body.len - p then return refused s (errors.alert 50)
  if context != 0 then return refused s (errors.alert 47)
  let size = tls.take body p 2
  if p < 0 || size != body.len - p then return refused s (errors.alert 50)
  var seen = arr 8192 byte
  var signatures = false
  while p < body.len {
    let id = tls.take body p 2
    let n = tls.take body p 2
    if p < 0 || n > body.len - p then return refused s (errors.alert 50)
    let bit = byte 1 << byte (id % 8)
    if seen[id / 8] & bit != 0 then return refused s (errors.alert 47)
    seen[id / 8] = seen[id / 8] | bit
    if id == 13 || id == 50 then {
      var j = p
      let schemes = tls.take body j 2
      if n < 4 || schemes != n - 2 || schemes % 2 != 0 then return refused s (errors.alert 50)
      if id == 13 then signatures = true
    } else if id == 0 || id == 10 || id == 16 || id >= 41 && id <= 45 || id == 49 || id == 51 || id == 57 then {
      return refused s (errors.alert 47)
    }
    p = p + n
  }
  if !signatures then return refused s (errors.alert 109)
  s.requested = true
  true
}

-- message records the four-byte handshake header and this body before
-- dispatching CertificateVerify. The transcript prefix stays immutable.
fn certificate s ref State, body str, wall int, now int -> bool = {
  var p = 0
  if tls.take body p 1 != 0 then return refused s (errors.alert 50)
  let length = tls.take body p 3
  if p < 0 || length != body.len - p then return refused s (errors.alert 50)
  let n = tls.take body p 3
  if p < 0 || n < 1 || n > body.len - p - 2 then return refused s (errors.alert 50)
  let start = p
  let leaf = body[p..p + n]
  p = p + n
  if tls.take body p 2 != 0 then return refused s (errors.alert 50)
  var alert = 0
  var expiry = 0
  if let key = x509.chain leaf body[p..body.len] s.ca[0..s.casize] s.host[0..s.hostsize] wall alert expiry then {
    s.key = key
    if s.pqpin then s.key.offset = s.used + 4 + start + key.offset
    s.authfrom = wall
    s.authuntil = if expiry < wall + MAX_RESUMPTION_LIFETIME then expiry else wall + MAX_RESUMPTION_LIFETIME
    let span = (s.authuntil - wall) * 1000000000
    s.authdeadline = if now <= 0x7fffffffffffffff - span then now + span else 0x7fffffffffffffff
    return true
  }
  refused s (errors.alert alert)
}

fn signature s ref State, body str -> bool = {
  var p = 0
  let scheme = tls.take body p 2
  let n = tls.take body p 2
  if p < 0 || n < 1 || n != body.len - p then return refused s (errors.alert 50)
  var signed = arr 130 byte
  for i in 0..64 { signed[i] = 32 }
  let context = "TLS 1.3, server CertificateVerify"
  var end = 64
  tls.append signed end context
  end = end + 1
  tls.append signed end (sha256 s.transcript[0..s.used])
  if s.pqpin then {
    if scheme != int x509.MLDSA65 || s.key.scheme != x509.MLDSA65 then return refused s (errors.alert 47)
    let start = s.key.offset
    if start < 0 || start > s.used - mldsa.PublicBytes then return refused s (errors.alert 51)
    if !mldsa.verify s.transcript[start..start + mldsa.PublicBytes] "" signed[0..end] body[p..body.len] then return refused s (errors.alert 51)
    return true
  }
  if scheme != int x509.ECDSA256 && scheme != int x509.ECDSA384 && scheme != int x509.ED25519 then return refused s (errors.alert 47)
  if !x509.verify s.key (u16 scheme) signed[0..end] body[p..body.len] then return refused s (errors.alert 51)
  true
}

-- Certificate with an empty request context and certificate_list.
fn serverfinished s ref State, bytes str -> bool = {
  if bytes.len != 36 then return refused s (errors.alert 50)
  let expected = tls.finished s.secrets.server (sha256 s.transcript[0..s.used])
  var diff = byte 0
  for i in 0..32 { diff = diff | expected[i] ^ bytes[4 + i] }
  if diff != 0 then return refused s (errors.alert 51)
  if !record s bytes then return false
  let transcript = sha256 s.transcript[0..s.used]
  let app = tls.application s.secrets.handshake transcript
  keys.install s.app app.server app.client
  var finishhash = transcript
  if s.requested then {
    tls.put s.clientflight s.clientsize 4 0x0b000004
    tls.put s.clientflight s.clientsize 4 0
    if !record s s.clientflight[0..s.clientsize] then return false
    finishhash = sha256 s.transcript[0..s.used]
  }
  let start = s.clientsize
  tls.put s.clientflight s.clientsize 4 0x14000020
  tls.append s.clientflight s.clientsize (tls.finished s.secrets.client finishhash)
  if !record s s.clientflight[start..s.clientsize] then return false
  s.resmaster = crypto.expand app.handshake "res master" (sha256 s.transcript[0..s.used]) 32
  s.secrets = tls.Secrets { }
  s.verified = true
  true
}

-- RFC 8446 4.6.1: derive a distinct PSK from the ticket nonce; its
-- lifetime cannot extend the original certificate-authenticated trust.
fn ticket s ref State, bytes str, wall int, now int -> int = {
  let malformed = errors.alert 50
  var p = 0
  let lifetime = tls.take bytes p 4
  let ageadd = tls.take bytes p 4
  let nonce = tls.take bytes p 1
  if p < 0 || lifetime > 604800 || nonce > bytes.len - p then return malformed
  let noncepos = p
  p = p + nonce
  let size = tls.take bytes p 2
  if p < 0 || size == 0 || size > bytes.len - p then return malformed
  let ticketpos = p
  p = p + size
  let exts = tls.take bytes p 2
  if p < 0 || exts != bytes.len - p then return malformed
  var early = false
  while p < bytes.len {
    let id = tls.take bytes p 2
    let n = tls.take bytes p 2
    if p < 0 || n > bytes.len - p then return malformed
    if id == 42 then {
      if early || n != 4 then return malformed
      if tls.take bytes p 4 != 0xffffffff then return errors.PROTOCOL_VIOLATION
      early = true
    } else {
      p = p + n
    }
  }
  if lifetime > 0 && wall >= s.authfrom && wall < s.authuntil && now < s.authdeadline && size <= s.newticket.bytes.len then {
    var out = Ticket { size = size, ageadd = ageadd, received = now, issued = wall, authuntil = s.authuntil, authdeadline = s.authdeadline, scope = s.scope, early = early }
    out.validuntil = if wall + lifetime < s.authuntil then wall + lifetime else s.authuntil
    out.psk = crypto.expand s.resmaster "resumption" bytes[noncepos..noncepos + nonce] 32
    for i in 0..size { out.bytes[i] = bytes[ticketpos + i] }
    out.group = s.group
    out.params = Params { idlems = s.params.idlems, data = s.params.data, bidilocal = s.params.bidilocal, bidiremote = s.params.bidiremote, streams = s.params.streams, unidata = s.params.unidata, unistreams = s.params.unistreams, activeids = s.params.activeids }
    s.newticket = out
  }
  0
}

-- The raw group secret lives only while installing the handshake keys.
-- The scrubbed return covers both successful and refused ServerHellos.
scrub fn serverkeys s ref State, bytes str -> bool = {
  var alert = 0
  let agreement = tls.serverhello bytes[4..bytes.len] s.ephemeral s.offered s.resumed alert
  s.ephemeral = tls.Ephemeral { }
  var installed = false
  if let shared = agreement then {
    if record s bytes then {
      if !s.resumed then erasebytes s.psk
      s.group = shared.group
      let size = if shared.group == tls.X25519MLKEM768 then 64 else 32
      s.secrets = tls.derive shared.secret[0..size] (sha256 s.transcript[0..s.used]) s.psk
      s.hsread = crypto.traffic s.secrets.server
      s.hswrite = crypto.traffic s.secrets.client
      s.hsready = true
      s.phase = 2
      installed = true
    }
  } else s.error = errors.alert alert
  erasebytes s.psk
  installed
}

fn message s ref State, level packet.Level, bytes str, peerscid str, wall int, now int -> bool = {
  let kind = bytes[0]
  let body = bytes[4..bytes.len]
  if level == packet.Initial && s.phase == 1 && kind == 2 then { return serverkeys s bytes }
  if level == packet.Application then {
    if kind == 13 then return refused s errors.PROTOCOL_VIOLATION
    if !s.verified || kind != 4 then return refused s (errors.alert 10)
    let error = ticket s body wall now
    if error != 0 then return refused s error
    return true
  }
  if level != packet.Handshake then return refused s (errors.alert 10)
  if s.resumed && (wall < s.authfrom || wall >= s.authuntil || now >= s.authdeadline) then {
    s.failedverify = true
    return refused s (errors.alert 45)
  }
  if s.phase == 2 && kind == 8 then {
    if !extensions s body peerscid then return false
    if s.resumed then s.phase = 4
  } else if s.phase == 3 && kind == 13 && !s.requested then {
    return certrequest s body && record s bytes
  } else if s.phase == 3 && kind == 11 then {
    if !certificate s body wall now then {
      s.failedverify = true
      return false
    }
  } else if s.phase == 4 && kind == 15 then {
    if !signature s body then {
      s.failedverify = true
      return false
    }
  } else if s.phase == 5 && kind == 20 then {
    if !serverfinished s bytes then {
      s.failedverify = true
      return false
    }
    s.phase = 6
    return true
  } else return refused s (errors.alert 10)
  if !record s bytes then return false
  s.phase = s.phase + 1
  true
}

-- A complete record or zero for an incomplete one; -1 for a message
-- larger than the level's fixed buffer even if it has not arrived yet.
fn recordsize bytes str, pos int, end int, capacity int -> int = {
  if end - pos < 4 then return 0
  let n = 4 + int bytes[pos + 1] * 65536 + int bytes[pos + 2] * 256 + int bytes[pos + 3]
  if n > capacity then return -1
  if n > end - pos then 0 else n
}

-- Recycle the delivered prefix only when a new frame would reach beyond
-- this window. Unconsumed data and its receipt bits move together, even
-- when the first remaining offset is not byte-aligned in the bitmap.
fn slidetickets s ref State = {
  let count = s.tused
  assert count > 0 && count <= s.tready
  for i in 0..s.tickets.len - count { s.tickets[i] = s.tickets[count + i] }
  let shift = byte (count % 8)
  for i in 0..s.tseen.len {
    let j = i + count / 8
    var bits = byte 0
    if j < s.tseen.len then {
      bits = s.tseen[j] >> shift
      if shift != 0 && j + 1 < s.tseen.len then bits = bits | s.tseen[j + 1] << 8 - shift
    }
    s.tseen[i] = bits
  }
  s.tbase = s.tbase + count
  s.tready = s.tready - count
  s.tused = 0
}

fn application s ref State, offset int, data str, peerscid str, wall int, now int -> bool = {
  var cursor = offset
  if cursor < s.tbase + s.tused then cursor = s.tbase + s.tused
  let end = offset + data.len
  while cursor < end {
    if end - s.tbase > s.tickets.len && s.tused > 0 then slidetickets s
    let limit = s.tbase + s.tickets.len
    if cursor >= limit then return refused s errors.CRYPTO_BUFFER_EXCEEDED
    let next = if end < limit then end else limit
    let error = insert s.tickets s.tseen s.tready (cursor - s.tbase) data[cursor - offset..next - offset]
    if error != 0 then return refused s error
    cursor = next
    loop {
      let n = recordsize s.tickets s.tused s.tready s.tickets.len
      if n < 0 then return refused s errors.CRYPTO_BUFFER_EXCEEDED
      if n == 0 then break
      let pos = s.tused
      if !message s packet.Application s.tickets[pos..pos + n] peerscid wall now then return false
      s.tused = pos + n
    }
  }
  true
}

-- RFC 9001 section 4.1.3. A buffered suffix, including one above a
-- hole, cannot become a handshake message after TLS changes level.
fn feed s ref State, level packet.Level, offset int, data str, peerscid str, wall int, now int -> bool = {
  if s.failed then return false
  if offset < 0 || data.len > 0x3fffffffffffffff - offset then {
    s.failed = true
    return refused s errors.FRAME_ENCODING
  }
  if level == packet.Application then {
    let ok = application s offset data peerscid wall now
    s.failed = !ok
    return ok
  }
  if level == packet.Initial then {
    if data.len > 0 then s.iend = recovery.larger s.iend (offset + data.len)
    if s.hsready && s.iend > s.iused then s.error = errors.PROTOCOL_VIOLATION else s.error = insert s.initial s.iseen s.iready offset data
  } else if level == packet.Handshake then {
    if data.len > 0 then s.fend = recovery.larger s.fend (offset + data.len)
    if s.verified && s.fend > s.fused then s.error = errors.PROTOCOL_VIOLATION else s.error = insert s.flight s.fseen s.fready offset data
  }
  if s.error != 0 then {
    s.failed = true
    return false
  }
  loop {
    var ok = true
    var n = 0
    if level == packet.Initial then {
      n = recordsize s.initial s.iused s.iready (s.initial.len - s.iused)
      if n > 0 then {
        let start = s.iused
        s.iused = start + n
        ok = message s level s.initial[start..start + n] peerscid wall now
      }
    } else {
      n = recordsize s.flight s.fused s.fready (s.flight.len - s.fused)
      if n > 0 then {
        let start = s.fused
        s.fused = start + n
        ok = message s level s.flight[start..start + n] peerscid wall now
      }
    }
    if ok && (s.hsready && s.iend > s.iused || s.verified && s.fend > s.fused) then {
      s.failed = true
      return refused s errors.PROTOCOL_VIOLATION
    }
    if n < 0 || !ok then {
      if n < 0 then s.error = errors.CRYPTO_BUFFER_EXCEEDED
      assert s.error != 0
      s.failed = true
      return false
    }
    if n == 0 then return true
  }
  false
}
