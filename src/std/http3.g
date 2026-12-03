-- Anonymous HTTP/3 GET. RFC 9114 sections 4, 6 and 7. QPACK uses a zero
-- dynamic table. One request owns its connection and control stream.
type Origin = rec
  host buffer 253 byte,
  authority buffer 260 byte,
  prefix buffer 1024 byte,
  port u16

-- The URL Standard treats a final decimal or hexadecimal number as IPv4.
-- Read origins authenticate a DNS subjectAltName.
fn endsinnumber host str -> bool = {
  var start = host.len
  while start > 0 && host[start - 1] != 46 { start = start - 1 }
  let hex = host.len - start >= 2 && host[start] == 48 && quic.x509.lower host[start + 1] == 120
  if hex then start = start + 2
  for c in host[start..host.len] {
    if c >= 48 && c <= 57 then continue
    let lower = quic.x509.lower c
    if !hex || lower < 97 || lower > 102 then return false
  }
  true
}

fn base bytestext str -> opt Origin = {
  if bytestext.len < 9 || bytestext.len > 1024 || !ap.equal bytestext[0..8] "https://" then return None
  var o = Origin { port = 443 }
  var p = 8
  while p < bytestext.len && bytestext[p] != 47 && bytestext[p] != 58 {
    if o.host.len == 253 then return None
    push o.host bytestext[p]
    p = p + 1
  }
  if !quic.x509.dnsname o.host || endsinnumber o.host then return None
  if p < bytestext.len && bytestext[p] == 58 then {
    p = p + 1
    var port = 0
    while p < bytestext.len && bytestext[p] != 47 {
      if bytestext[p] < 48 || bytestext[p] > 57 || port > 6553 then return None
      port = port * 10 + int bytestext[p] - 48
      p = p + 1
    }
    if port < 1 || port > 65535 then return None
    o.port = u16 port
  }
  if p - 8 > 260 then return None
  for b in bytestext[8..p] { push o.authority b }
  var end = bytestext.len
  while end > p && bytestext[end - 1] == 47 { end = end - 1 }
  var start = p
  for i in p..end {
    let b = bytestext[i]
    if b <= 32 || b >= 127 || b == 35 || b == 37 || b == 63 || b == 92 then return None
    if b == 47 then {
      if ap.equal bytestext[start..i] "." || ap.equal bytestext[start..i] ".." then return None
      start = i + 1
    }
    push o.prefix b
  }
  if ap.equal bytestext[start..end] "." || ap.equal bytestext[start..end] ".." then return None
  Some o
}

fn integer out ref buffer byte, first byte, mask int, value int = {
  if value < mask then {
    push out (first | byte value)
    return
  }
  push out (first | byte mask)
  var n = value - mask
  while n >= 128 {
    push out (128 | byte (n % 128))
    n = n / 128
  }
  push out (byte n)
}

-- accept-encoding: identity, a literal with static name reference 31
fn get s ref quic.Stream, o ref Origin, digest arr 32 byte -> bool = {
  var block = buffer byte
  push block 0
  push block 0
  push block 209
  push block 215
  push block 80
  integer block 0 127 o.authority.len
  for b in o.authority { push block b }
  push block 81
  let key = base58.encode digest
  integer block 0 127 (o.prefix.len + 1 + key.len)
  for b in o.prefix { push block b }
  push block 47
  for b in key { push block b }
  integer block 80 15 31
  push block 8
  for b in "identity" { push block b }
  var header = arr 9 byte
  header[0] = 1
  var pos = 1
  quic.packet.put header pos block.len
  ap.writebytes s header[0..pos] && ap.writebytes s block && quic.finish s == quic.Ok
}

fn control conn ref quic.Connection -> opt quic.Stream = {
  let until = monotime () + 10sec
  while monotime () < until {
    let status, ready = quic.stream conn quic.OpenUni
    if let stream = ready then {
      var s = stream
      var settings = arr 3 byte
      settings[1] = 4
      if ap.writebytes s settings then return Some s
      return None
    }
    if status != quic.Again then return None
  }
  None
}

-- A request needs to distinguish a clean FIN between frames from a short
-- DATA frame. The ordinary AP reader already bounds an idle stream gap.
fn frameint r ref ap.Reader, s ref quic.Stream -> int = {
  var b = arr 8 byte
  if r.begin == r.end then {
    loop {
      if r.deadline != 0 && monotime () >= r.deadline then return -2
      let result = quic.waitread s
      if result.status == quic.Again then continue
      if result.status == quic.Eof then return -1
      if result.status != quic.Ok then return -2
      r.begin = 0
      r.end = result.bytes.len
      for i in 0..r.end { r.pending[i] = result.bytes[i] }
      if r.idle != 0 then r.deadline = monotime () + r.idle
      break
    }
  }
  let n = int (u64 1 << u64 (r.pending[r.begin] >> 6))
  if !ap.take r s b[0..n] then return -2
  var pos = 0
  quic.packet.number b[0..n] pos
}

type Body = rec
  reader ap.Reader,
  remaining int,
  expected int,
  consumed int,
  headers bool,
  trailers bool

-- Return the available DATA length, zero on a clean end, or a negative
-- status on failure. Extension frames are skipped with bounded scratch.
fn next body ref Body, s ref quic.Stream -> int = {
  if body.remaining > 0 then return body.remaining
  loop {
    let kind = frameint body.reader s
    if kind == -1 then return if body.headers && body.consumed == body.expected then 0 else -2
    if kind < 0 then return -1
    let size = frameint body.reader s
    if size < 0 then return -1
    if kind == 0 then {
      if !body.headers || body.trailers || size > body.expected - body.consumed then return -2
      if size > 0 then {
        body.remaining = size
        return size
      }
    } else if kind == 1 then {
      var bytes = arr 8192 byte
      if size > bytes.len || body.trailers then return -2
      if !ap.take body.reader s bytes[0..size] then return -1
      let code = qpack.response bytes[0..size] body.expected body.headers
      if code >= 100 && code < 200 && code != 101 then continue
      if code > 200 then return -3
      if code != 200 then return -2
      body.trailers = body.headers
      body.headers = true
    } else {
      if kind >= 2 && kind <= 9 || kind == 13 then return -2
      var scratch = arr 2048 byte
      var left = size
      while left > 0 {
        let n = if left < scratch.len then left else scratch.len
        if !ap.take body.reader s scratch[0..n] then return -1
        left = left - n
      }
    }
  }
}

fn read body ref Body, s ref quic.Stream, dst view byte -> int = {
  let left = next body s
  if left <= 0 then return left
  let n = if left < dst.len then left else dst.len
  if !ap.take body.reader s dst[0..n] then return -1
  body.remaining = left - n
  body.consumed = body.consumed + n
  n
}
