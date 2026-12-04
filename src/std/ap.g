-- Control framing for garden-ap/2 and garden-blob/2.
const ALPN str = "garden-ap/2"

const IDENTIFY byte = 1
const WELCOME byte = 4
const SIGNIN byte = 1
const CHALLENGE byte = 2
const PROOF byte = 3
const SIGNEDIN byte = 4
const RESUME byte = 5
const RESUMED byte = 6
const DENIED byte = 7
const TOKEN byte = 8
const JOIN byte = 16
const JOINED byte = 17
const PRESENCE byte = 18
const LEAVE byte = 20
const LEFT byte = 21
const SEND byte = 32
const MESSAGE byte = 33
const ACCEPTED byte = 34
const UNAVAILABLE byte = 35

type Reader = rec
  pending arr 2048 byte,
  begin int,
  end int,
  deadline MonoTime,
  limit MonoTime,
  idle Duration,
  malformed bool

fn header op byte, size int -> arr 5 byte = {
  var bytes = arr 5 byte
  for i in 0..4 { bytes[i] = byte (u32 (size + 1) >> u32 (8 * (3 - i)) & 255) }
  bytes[4] = op
  bytes
}

fn identify account arr 16 byte -> buffer 21 byte = {
  var data = buffer 21 byte
  for b in header IDENTIFY 16 { push data b }
  for b in account { push data b }
  data
}

fn writebytes s ref quic.Stream, data str -> bool = writebytesuntil s data (monotime () + 10sec)

fn writebytesuntil s ref quic.Stream, data str, deadline MonoTime -> bool = writeguarded s data deadline {
  true
}

fn writeguarded s ref quic.Stream, data str, deadline MonoTime, current (fn -> bool) -> bool = {
  var pos = 0
  while pos < data.len {
    if !current () || monotime () >= deadline then return false
    let end = if data.len < pos + 2048 then data.len else pos + 2048
    let status = quic.write s data[pos..end]
    if status == quic.Ok then pos = end else if status != quic.Again then return false
  }
  true
}

fn writeframe s ref quic.Stream, op byte, body str -> bool = writeframeuntil s op body (monotime () + 10sec)

fn writeframeuntil s ref quic.Stream, op byte, body str, deadline MonoTime -> bool = {
  if body.len > 16440 then return false
  var data = buffer 16445 byte
  for b in header op body.len { push data b }
  for b in body { push data b }
  writebytesuntil s data deadline
}

-- Returns false on a stream gap. readframe discards the reader on any error.
-- WaitRead may have crossed the frame deadline even when it returned bytes.
fn take r ref Reader, s ref quic.Stream, dest view byte -> bool = takestatus r s dest == quic.Ok

fn takestatus r ref Reader, s ref quic.Stream, dest view byte -> quic.Status = {
  var used = 0
  while used < dest.len {
    let now = monotime ()
    if r.deadline != 0 && now >= r.deadline || r.limit != 0 && now >= r.limit then return quic.Again
    if r.begin == r.end then {
      let result = quic.waitread s
      if result.status == quic.Again then continue
      if result.status != quic.Ok then return result.status
      if r.idle != 0 then {
        let arrived = monotime ()
        if r.deadline != 0 && arrived >= r.deadline then return quic.Again
        r.deadline = arrived + r.idle
      }
      for i in 0..result.bytes.len { r.pending[i] = result.bytes[i] }
      r.begin = 0
      r.end = result.bytes.len
      continue
    }
    let n = if r.end - r.begin < dest.len - used then r.end - r.begin else dest.len - used
    for i in 0..n { dest[used + i] = r.pending[r.begin + i] }
    used = used + n
    r.begin = r.begin + n
  }
  quic.Ok
}

fn readframe r ref Reader, s ref quic.Stream -> arr byte = {
  var header = arr 4 byte
  if !take r s header then return copy ""
  var n = 0
  for b in header { n = n * 256 + int b }
  if n < 1 || n > 16441 then {
    r.malformed = true
    return copy ""
  }
  var data = arr 16441 byte
  if !take r s data[0..n] then return copy ""
  copy data[0..n]
}

fn topic root str -> arr 32 byte = {
  assert root.len == 32
  var input = buffer 64 byte
  for b in "garden.ap.source.topic.v1" { push input b }
  push input 0
  for b in root { push input b }
  sha256 input
}

type Envelope = enum#u32 SourceEnvelope#0 | StoreEnvelope#1

fn key envelope Envelope, root str, sender str -> crypto.Keys = {
  assert root.len == 32 && sender.len == 16
  let salt = match envelope {
    SourceEnvelope => "garden.ap.source.key.v2"
    StoreEnvelope => "garden.store.envelope.v1"
  }
  let prk = quic.crypto.hmac salt root
  var info = buffer 17 byte
  for b in sender { push info b }
  push info 1
  let secret = quic.crypto.hmac prk info
  crypto.Keys { crypto.schedule secret }
}

fn aad room str, sender str, dest str, seq u64, total int -> buffer 98 byte = {
  assert room.len == 32 && sender.len == 16 && dest.len == 16
  var data = buffer 98 byte
  for b in "garden.ap.envelope.v2" { push data b }
  push data 0
  for b in room { push data b }
  for b in sender { push data b }
  for b in dest { push data b }
  var counter = arr 8 byte
  quic.crypto.putbe counter seq
  for b in counter { push data b }
  for i in 0..4 { push data (byte (u32 total >> u32 (8 * (3 - i)) & 255)) }
  data
}

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

type Member = rec peer arr 16 byte, account arr 16 byte, seq u64

type Session = rec
  id arr 16 byte,
  account arr 16 byte,
  token arr 32 byte,
  display buffer 254 byte,
  root arr 32 byte,
  envelope Envelope,
  room arr 32 byte,
  seq u64,
  ack u64,
  peers arr 31 Member

-- Admission ends at WELCOME. Only an explicit share joins a source topic.
type Admission = enum#u32 Unreachable#0 | Refused#1 | Admitted#2

fn challenge r ref Reader, s ref quic.Stream, nonce ref arr 32 byte -> bool = {
  r.deadline = monotime () + 10sec
  let frame = readframe r s
  if frame.len != 33 || frame[0] != CHALLENGE then return false
  for i in 0..32 { nonce[i] = frame[1 + i] }
  true
}

type Login = enum#u32 EmailLogin#1 | BlobLogin#2

-- SignAccount reconstructs the protocol-specific transcript from the peer
-- name, selector and nonce. A dual credential also binds its account and
-- public keys before signing. The caller rechecks its account before send.
fn transcript name str, identity str, login Login, nonce str -> arr byte = {
  assert nonce.len == 32
  var message = buffer 576 byte
  let domain = match login {
    EmailLogin => "garden.ap.email.v2\0"
    BlobLogin => "garden.blob.login.v2\0"
  }
  for b in domain { push message b }
  for b in name { push message b }
  push message 0
  for b in identity { push message b }
  if login == EmailLogin then push message 0
  for b in nonce { push message b }
  copy message[0..message.len]
}

const ACCOUNT_DOMAIN str = "garden.ap.account-proof.v1"

type AccountProof = rec account arr 16 byte, frame buffer 3379 byte

fn proofframe signature str, out ref buffer 3379 byte = {
  assert signature.len == 64 || signature.len == 3374 && signature[0] == 1
  trim out
  for b in header PROOF signature.len { push out b }
  for b in signature { push out b }
}

fn welcome r ref Reader, s ref quic.Stream, state ref Session -> Admission = {
  let welcome = readframe r s
  let zero = arr 16 byte
  if welcome.len == 1 && welcome[0] == DENIED then return Refused
  if welcome.len != 17 || welcome[0] != WELCOME || equal welcome[1..17] zero then return Unreachable
  for i in 0..16 { state.id[i] = welcome[i + 1] }
  Admitted
}

-- A relay control body is bounded by its opcode before reading any bytes.
fn prefix r ref Reader, s ref quic.Stream -> int, byte = {
  var h = arr 5 byte
  if !take r s h[0..4] then return 0, 0
  var length = 0
  for b in h[0..4] { length = 256 * length + int b }
  if length == 0 then {
    r.malformed = true
    return 0, 0
  }
  if !take r s h[4..5] then return 0, 0
  length, h[4]
}

fn control r ref Reader, s ref quic.Stream, size int, op byte -> arr byte = {
  let ok = (op == CHALLENGE || op == TOKEN || op == LEFT) && size == 33 || op == RESUMED && size == 17 || op == SIGNEDIN && size >= 66 && size <= 319 || op == DENIED && size == 1 || op == JOINED && size >= 33 && size <= 1056 && size % 33 == 0 || op == PRESENCE && size == 66 || (op == ACCEPTED || op == UNAVAILABLE) && size == 9
  if !ok then {
    r.malformed = true
    return copy ""
  }
  var f = arr 1056 byte
  f[0] = op
  if !take r s f[1..size] then return copy ""
  copy f[0..size]
}

fn signedin r ref Reader, s ref quic.Stream, state ref Session -> Admission = {
  let n, op = prefix r s
  if op == DENIED && n == 1 then return Refused
  if op != SIGNEDIN then {
    if n > 0 then r.malformed = true
    return Unreachable
  }
  let f = control r s n op
  if f.len == 0 then return Unreachable
  if equal f[17..33] (arr 16 byte) then {
    r.malformed = true
    return Unreachable
  }
  var pos = 65
  while pos < n {
    let cp, width = text.codepoint f pos
    if cp < 32 || cp >= 127 && cp <= 159 || cp == 0xffffffff then {
      r.malformed = true
      return Unreachable
    }
    pos = pos + width
  }
  for i in 0..16 {
    state.account[i] = f[1 + i]
    state.id[i] = f[17 + i]
  }
  for i in 0..32 { state.token[i] = f[33 + i] }
  for b in f[65..n] { push state.display b }
  Admitted
}

fn emailchallenge r ref Reader, s ref quic.Stream, email str, nonce ref arr 32 byte -> bool = {
  if !writeframe s SIGNIN email then return false
  let n, op = prefix r s
  if n != 33 || op != CHALLENGE then {
    if n > 0 then r.malformed = true
    return false
  }
  take r s nonce
}

fn snapshot r ref Reader, s ref quic.Stream, state ref Session -> bool = {
  r.deadline = monotime () + 10sec
  loop {
    let n, op = prefix r s
    if n == 0 then return false
    let f = control r s n op
    if f.len == 0 then return false
    if op == TOKEN then {
      for i in 0..32 { state.token[i] = f[i + 1] }
      continue
    }
    if op != JOINED || !equal state.room f[1..33] then {
      r.malformed = true
      return false
    }
    for i in 0..(n - 33) / 33 {
      let off = 33 + 33 * i
      if f[off + 32] != 1 || !present state f[off..off + 32] then {
        r.malformed = true
        return false
      }
    }
    r.deadline = 0
    return true
  }
  false
}

fn locate state ref Session, id str -> int = {
  for i in 0..31 { if equal state.peers[i].peer id then return i }
  -1
}

fn present state ref Session, record str -> bool = {
  let id = record[0..16]
  let zero = arr 16 byte
  let slot = locate state zero
  if slot < 0 || equal id zero || equal id state.id || locate state id >= 0 then return false
  for i in 0..16 {
    state.peers[slot].peer[i] = id[i]
    state.peers[slot].account[i] = record[16 + i]
  }
  state.peers[slot].seq = 0
  true
}

-- Apply a Presence to the same membership table populated by Joined.
fn presence state ref Session, frame str -> bool = {
  if frame.len != 66 || frame[0] != PRESENCE || !equal frame[1..33] state.room then return false
  if frame[65] == 1 then return present state frame[33..65]
  let id = frame[33..49]
  let slot = locate state id
  if frame[65] != 0 || equal id (arr 16 byte) || slot < 0 || !equal state.peers[slot].account frame[49..65] then return false
  state.peers[slot] = Member { }
  true
}

-- The producer fills aligned chunks. A short final chunk is padded only by
-- GHASH. One nonce, length block and tag cover the entire message.
fn sendstream state ref Session, dest str, size int, write (fn str -> bool), fill (fn int, view byte -> bool) -> bool = {
  if dest.len != 16 || size < 0 || size > 4294967206 || state.seq == 0xffffffffffffffff then return false
  state.seq = state.seq + 1
  var seq = arr 8 byte
  quic.crypto.putbe seq state.seq
  var head = buffer 61 byte
  for b in header SEND (size + 72) { push head b }
  for b in state.room { push head b }
  for b in dest { push head b }
  for b in seq { push head b }
  var keys = key state.envelope state.root state.id
  let auth = aad state.room state.id dest state.seq size
  var gcm = crypto.start keys auth
  var chunk = arr 2048 byte
  if size <= 1971 then {
    var packet = buffer 2048 byte
    for b in head { push packet b }
    if !fill 0 chunk[0..size] then return false
    crypto.update gcm keys state.seq 0 chunk[0..size] false
    for b in chunk[0..size] { push packet b }
    for b in crypto.finish gcm keys state.seq auth.len size { push packet b }
    return write packet
  }
  if !write head then return false
  var pos = 0
  while pos < size {
    let n = if size - pos < 2048 then size - pos else 2048
    if !fill pos chunk[0..n] then return false
    crypto.update gcm keys state.seq pos chunk[0..n] false
    if !write chunk[0..n] then return false
    pos = pos + n
  }
  write (crypto.finish gcm keys state.seq auth.len size)
}

type Delivery = rec sender arr 16 byte, direct bool, data arr byte

-- Stage is private to the caller until this function returns Some. A caller
-- can write each piece to an unpublished record and discard it on failure.
-- A selected store ignores broadcasts, other accounts and retired peers.
-- Drain their bytes to reach the next ordered Presence without publishing
-- a frame or changing the selected sender's replay window.
fn readmessage state ref Session, r ref Reader, s ref quic.Stream, n int, selected str, stage (fn int, str -> bool) -> opt Delivery = {
  if n < 89 then {
    r.malformed = true
    return None
  }
  var fields = arr 72 byte
  if !take r s fields then return None
  if !equal state.room fields[0..32] then {
    r.malformed = true
    return None
  }
  let sender = fields[32..48]
  let dest = fields[48..64]
  let direct = equal dest state.id
  if equal sender (arr 16 byte) || !direct && !equal dest (arr 16 byte) then {
    r.malformed = true
    return None
  }
  if selected.len != 0 && (!direct || !equal sender selected) then {
    var left = n - 73
    var discard = arr 2048 byte
    while left > 0 {
      let count = if left < 2048 then left else 2048
      if !take r s discard[0..count] then return None
      left = left - count
    }
    return Some Delivery { }
  }
  let slot = locate state sender
  let seq = quic.crypto.paddedword fields 64
  if slot < 0 || seq <= state.peers[slot].seq then {
    r.malformed = true
    return None
  }
  let size = n - 89
  var keys = key state.envelope state.root sender
  let auth = aad state.room sender dest seq size
  var gcm = crypto.start keys auth
  var pos = 0
  var chunk = arr 2048 byte
  while pos < size {
    let sizehere = if size - pos < 2048 then size - pos else 2048
    r.deadline = monotime () + 10sec
    if !take r s chunk[0..sizehere] then return None
    crypto.update gcm keys seq pos chunk[0..sizehere] true
    if !stage pos chunk[0..sizehere] then return None
    pos = pos + sizehere
  }
  var tag = arr 16 byte
  if !take r s tag then return None
  let expected = crypto.finish gcm keys seq auth.len size
  var diff = byte 0
  for i in 0..16 { diff = diff | tag[i] ^ expected[i] }
  if diff != 0 then {
    r.malformed = true
    return None
  }
  state.peers[slot].seq = seq
  Some Delivery { sender = state.peers[slot].peer, direct = direct }
}
