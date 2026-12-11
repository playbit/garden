-- The browser vsock is a byte stream to the page. It accepts only Base58 keys under
-- the base it advertises. Pulling one frame at a time bounds read-ahead.
type Port = rec
  out wchan arr byte,
  inbox rchan arr byte,
  bytes arr 4000 byte,
  pos int,
  end int

fn fill p ref Port -> bool = {
  if p.pos < p.end then return true
  if let data = recv p.inbox then {
    if data.len == 0 || data.len > p.bytes.len then return false
    p.pos = 0
    p.end = data.len
    for i in 0..data.len { p.bytes[i] = data[i] }
    return true
  }
  false
}

fn one p ref Port -> int = {
  if !fill p then return -1
  let n = int p.bytes[p.pos]
  p.pos = p.pos + 1
  n
}

-- A restarted filesystem can inherit the tail of its predecessor's reply.
-- Every reply echoes the request tag, whose first byte occurs only once in
-- the tag. At most one 2048-byte frame can be left from a previous request.
fn exchange p ref Port, packet ref arr 72 byte, op byte, dst view byte -> int = {
  packet[16] = op
  if !send p.out (copy packet[0..72]) then return -1
  var seen = 0
  var scanned = 0
  while seen < 16 {
    let b = one p
    if b < 0 || scanned > 4096 then return -1
    scanned = scanned + 1
    if b == int packet[seen] then seen = seen + 1 else seen = if b == 255 then 1 else 0
  }
  let hi = one p
  let lo = one p
  if hi < 0 || lo < 0 then return -1
  let length = hi * 256 + lo
  if length == 65535 then return -1
  if length > dst.len then return -2
  var used = 0
  while used < length {
    if !fill p then return -1
    let left = p.end - p.pos
    let n = if left < length - used then left else length - used
    for i in 0..n { dst[used + i] = p.bytes[p.pos + i] }
    p.pos = p.pos + n
    used = used + n
  }
  length
}

fn request p ref Port, q ref transfer.Open -> blobs.Status = {
  if q.upload || q.size < 0 then return blobs.Unavailable
  var packet = arr 72 byte
  if !randombytes packet[1..16] then return blobs.Unavailable
  packet[0] = 255
  for i in 1..16 { packet[i] = packet[i] & 127 }
  var data = arr 2052 byte
  let n = exchange p packet 0 data[0..2048]
  if n <= 0 || n > 1024 then return blobs.Unavailable
  if let _ = std.http3.base data[0..n] then { } else return blobs.Integrity
  if q.base.len > 0 && !std.ap.equal q.base data[0..n] then return blobs.Unavailable
  var base = buffer 1024 byte
  for i in 0..n { push base data[i] }
  let key = std.base58.encode q.digest
  packet[17] = byte key.len
  for i in 0..key.len { packet[18 + i] = key[i] }
  store packet 64 q.size
  let result = exchange p packet 1 data[0..2048]
  if result != 0 then return if result < -1 then blobs.Integrity else blobs.Unavailable
  let output, input = channel arr byte 1
  if send q.reply transfer.Offer { base = base, body = Some input } then {
    loop {
      let count = exchange p packet 2 data[4..data.len]
      if !send output (transfer.chunk count data) || count <= 0 then break
    }
  }
  blobs.Ok
}

fn serve requests rchan transfer.Open, tx wchan arr byte, rx rchan arr byte -> int = {
  var p = Port { out = tx, inbox = rx }
  for opened in requests {
    var q = opened
    let status = request p q
    if status != blobs.Ok then { let _ = send q.reply transfer.Offer { status = status } }
  }
  0
}
