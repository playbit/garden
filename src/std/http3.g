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
-- A server can send its complete response and stop reading our request
-- before FIN. Its STOP only affects the sending direction (RFC 9114 §4.1).
-- A peer close can also leave a whole response, including FIN, queued for read.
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
  let deadline = monotime () + 10sec
  var status = ap.writestatus s header[0..pos] deadline
  if status == quic.Ok then status = ap.writestatus s block deadline
  if status == quic.Ok then status = quic.finish s
  status == quic.Ok || status == quic.StreamReset || status == quic.Lost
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

-- A FIN before the next frame type can end a complete response. Inside a
-- frame a FIN truncates it (RFC 9114 section 7.1). A reset or timeout
-- makes the response unavailable in either position.
const FIN int = -4

const DISCONNECTED int = -5

-- RFC 9114 section 8 and RFC 9204 section 6 wire errors. A descriptor
-- mismatch or a non-200 status is a local object failure, with no wire error.
const FRAME_UNEXPECTED int = 0x105

const FRAME_ERROR int = 0x106
const EXCESSIVE_LOAD int = 0x107
const ID_ERROR int = 0x108
const MESSAGE_ERROR int = 0x10e
const DECOMPRESSION_FAILED int = 0x200

fn required r ref ap.Reader, s ref quic.Stream, dst view byte -> int = {
  let status = ap.takestatus r s dst
  if status == quic.Ok then 0 else if status == quic.Eof then -FRAME_ERROR else if status == quic.Lost || status == quic.Drained then DISCONNECTED else -1
}

fn frameint r ref ap.Reader, s ref quic.Stream -> int = {
  var b = arr 8 byte
  let first = ap.takestatus r s b[0..1]
  if first != quic.Ok then return if first == quic.Eof then FIN else if first == quic.Lost || first == quic.Drained then DISCONNECTED else -1
  let n = int (u64 1 << u64 (b[0] >> 6))
  let failure = required r s b[1..n]
  if failure < 0 then return failure
  var pos = 0
  quic.packet.number b[0..n] pos
}

type Body = rec
  reader ap.Reader,
  remaining int,
  expected int,
  consumed int,
  declared bool,
  wireerror u64,
  headers bool,
  trailers bool

-- Return the available DATA length, zero on a clean end, or a negative
-- status on failure. Extension frames are skipped with bounded scratch.
-- No MAX_PUSH_ID was sent. A promise still needs a complete Push ID.
fn next body ref Body, s ref quic.Stream -> int = {
  if body.remaining > 0 then return body.remaining
  loop {
    let kind = frameint body.reader s
    if kind == FIN then {
      if !body.headers || body.declared && body.consumed != body.expected then return -MESSAGE_ERROR
      return if body.consumed == body.expected then 0 else -2
    }
    if kind < 0 then return kind
    let size = frameint body.reader s
    if size == FIN then return -FRAME_ERROR
    if size < 0 then return size
    if kind == 0 then {
      if !body.headers || body.trailers then return -FRAME_UNEXPECTED
      if size > body.expected - body.consumed then return if body.declared then -MESSAGE_ERROR else -2
      if size > 0 then {
        body.remaining = size
        return size
      }
    } else if kind == 1 then {
      var bytes = arr 8192 byte
      if body.trailers then return -FRAME_UNEXPECTED
      if size > bytes.len then return -EXCESSIVE_LOAD
      let failure = required body.reader s bytes[0..size]
      if failure < 0 then return failure
      var length = -1
      let code = qpack.response bytes[0..size] body.headers length
      if code < 0 then return code
      if code >= 100 && code < 200 && code != 101 then continue
      if code > 200 then return -3
      if length >= 0 && length != body.expected then return -2
      if !body.headers then body.declared = length >= 0
      body.trailers = body.headers
      body.headers = true
    } else {
      if kind == 5 then {
        if size == 0 then return -FRAME_ERROR
        var id = arr 8 byte
        let failure = required body.reader s id[0..1]
        if failure < 0 then return failure
        let n = int (u64 1 << u64 (id[0] >> 6))
        if n > size then return -FRAME_ERROR
        let rest = required body.reader s id[1..n]
        if rest < 0 then return rest
        return -ID_ERROR
      }
      if kind >= 2 && kind <= 9 || kind == 13 then return -FRAME_UNEXPECTED
      var scratch = arr 2048 byte
      var left = size
      while left > 0 {
        let n = if left < scratch.len then left else scratch.len
        let failure = required body.reader s scratch[0..n]
        if failure < 0 then return failure
        left = left - n
      }
    }
  }
}

fn read body ref Body, s ref quic.Stream, dst view byte -> int = {
  var result = next body s
  if result > 0 then {
    let n = if result < dst.len then result else dst.len
    let failure = required body.reader s dst[0..n]
    if failure == 0 then {
      body.remaining = body.remaining - n
      body.consumed = body.consumed + n
      return n
    }
    result = failure
  }
  if result <= -0x100 then {
    body.wireerror = u64 (0 - result)
    return -2
  }
  if result == DISCONNECTED then -1 else result
}
