-- The Garden access point protocol. These functions encode and read garden-ap/1
-- frames on an authenticated QUIC stream. The system client lives in sys.ap.

-- garden-ap/1, one framed conversation per authenticated stream.
-- Keep unread bytes across calls because one QUIC read may span frames.
const IDENTIFY byte = 1

const CHALLENGE byte = 2
const PROOF byte = 3
const WELCOME byte = 4
const EMAIL byte = 5
const IDENTITY byte = 6
const DENIED byte = 7
const JOIN byte = 16
const SNAPSHOT byte = 17
const PRESENT byte = 18
const GONE byte = 19
const SEND byte = 32
const DELIVERY byte = 33
const ACCEPTED byte = 34
const UNAVAILABLE byte = 35

type Reader = rec
  pending arr 2048 byte,
  begin int,
  end int,
  deadline MonoTime,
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

fn writebytesuntil s ref quic.Stream, data str, deadline MonoTime -> bool = {
  var pos = 0
  while pos < data.len {
    if monotime () >= deadline then return false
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
fn take r ref Reader, s ref quic.Stream, dest view byte -> bool = {
  var used = 0
  while used < dest.len {
    if r.deadline != 0 && monotime () >= r.deadline then return false
    if r.begin == r.end then {
      let result = quic.waitread s
      if result.status == quic.Again then continue
      if result.status != quic.Ok then return false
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
  true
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

fn key root str, sender str -> crypto.Keys = {
  assert root.len == 32 && sender.len == 16
  let prk = quic.crypto.hmac "garden.ap.source.key.v1" root
  var info = buffer 17 byte
  for b in sender { push info b }
  push info 1
  let secret = quic.crypto.hmac prk info
  crypto.Keys { crypto.schedule secret }
}

fn aad room str, sender str, dest str, seq u64 -> buffer 94 byte = {
  assert room.len == 32 && sender.len == 16 && dest.len == 16
  var data = buffer 94 byte
  for b in "garden.ap.envelope.v1" { push data b }
  push data 0
  for b in room { push data b }
  for b in sender { push data b }
  for b in dest { push data b }
  var counter = arr 8 byte
  quic.crypto.putbe counter seq
  for b in counter { push data b }
  data
}

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

type Member = rec peer arr 16 byte, seq u64

type Session = rec
  id arr 16 byte,
  root arr 32 byte,
  room arr 32 byte,
  seq u64,
  ack u64,
  peers arr 31 Member

-- Admission ends at WELCOME. Only an explicit share joins a source topic.
type Admission = enum u32 Unreachable#0 | Refused#1 | Admitted#2

fn challenge r ref Reader, s ref quic.Stream -> arr byte = {
  r.deadline = monotime () + 10sec
  let frame = readframe r s
  if frame.len != 33 || frame[0] != CHALLENGE then return copy ""
  copy frame[1..33]
}

type Login = enum u32 RelayLogin#0 | EmailLogin#1 | BlobLogin#2

-- The caller can check that it still owns the account after reading the
-- challenge and before offering this signed request to the transport.
fn proof name str, identity str, seed str, login Login, nonce str -> buffer 69 byte = {
  assert nonce.len == 32
  var message = buffer 576 byte
  let domain = match login {
    RelayLogin => "garden.ap.login.v1\0"
    EmailLogin => "garden.ap.email.v1\0"
    BlobLogin => "garden.blob.login.v1\0"
  }
  for b in domain { push message b }
  for b in name { push message b }
  push message 0
  for b in identity { push message b }
  if login == EmailLogin then push message 0
  for b in nonce { push message b }
  let signature = sign.signature seed message
  var request = buffer 69 byte
  for b in header PROOF 64 { push request b }
  for b in signature { push request b }
  request
}

fn welcome r ref Reader, s ref quic.Stream, state ref Session -> Admission = {
  let welcome = readframe r s
  let zero = arr 16 byte
  if welcome.len == 1 && welcome[0] == DENIED then return Refused
  if welcome.len != 17 || welcome[0] != WELCOME || equal welcome[1..17] zero then return Unreachable
  for i in 0..16 { state.id[i] = welcome[i + 1] }
  Admitted
}

fn loginemail r ref Reader, s ref quic.Stream, name str, email str, seed str, state ref Session -> Admission = {
  if !writeframe s EMAIL email then return Unreachable
  let nonce = challenge r s
  if nonce.len == 32 then {
    let request = proof name email seed EmailLogin nonce
    if writebytes s request then return welcome r s state
  }
  Unreachable
}

fn snapshot r ref Reader, s ref quic.Stream, state ref Session -> bool = {
  r.deadline = monotime () + 10sec
  let snap = readframe r s
  if snap.len == 0 || snap[0] != SNAPSHOT || (snap.len - 1) % 32 != 0 || snap.len > 993 then return false
  for i in 0..(snap.len - 1) / 32 {
    let off = 1 + 32 * i
    if !present state snap[off..off + 16] then return false
  }
  r.deadline = 0
  true
}

fn locate state ref Session, id str -> int = {
  for i in 0..31 { if equal state.peers[i].peer id then return i }
  -1
}

fn present state ref Session, id str -> bool = {
  let zero = arr 16 byte
  let slot = locate state zero
  if slot < 0 || equal id zero || equal id state.id || locate state id >= 0 then return false
  for i in 0..16 { state.peers[slot].peer[i] = id[i] }
  state.peers[slot].seq = 0
  true
}

fn transmit state ref Session, s ref quic.Stream, dest str, data str -> bool = {
  if dest.len != 16 || data.len > 16384 || state.seq == 0xffffffffffffffff then return false
  state.seq = state.seq + 1
  var frame = arr 16424 byte
  for i in 0..16 { frame[i] = dest[i] }
  quic.crypto.putbe frame[16..24] state.seq
  for i in 0..data.len { frame[24 + i] = data[i] }
  var keys = key state.root state.id
  let auth = aad state.room state.id dest state.seq
  let end = 40 + data.len
  if !crypto.seal keys state.seq auth frame[24..end] then return false
  writeframe s SEND frame[0..end]
}

type Delivery = rec sender arr 16 byte, direct bool, data arr byte

fn delivery state ref Session, frame view byte -> opt Delivery = {
  if frame.len < 57 || frame.len > 16441 || frame[0] != DELIVERY then return None
  let zero = arr 16 byte
  let sender = frame[1..17]
  let dest = frame[17..33]
  let direct = equal dest state.id
  if equal sender zero || !direct && !equal dest zero then return None
  let n = locate state sender
  if n < 0 then return None
  let seq = quic.crypto.paddedword frame 33
  if seq <= state.peers[n].seq then return None
  var keys = key state.root sender
  let auth = aad state.room sender dest seq
  if !crypto.open keys seq auth frame[41..frame.len] then return None
  state.peers[n].seq = seq
  Some Delivery { state.peers[n].peer, direct, copy frame[41..frame.len - 16] }
}
