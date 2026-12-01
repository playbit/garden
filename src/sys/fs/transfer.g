-- Whole-blob transfers on a certificate-verified garden-blob/2 stream.
-- The account owner opens only the configured public retained provider.
-- Keep the connection alive until the filesystem has consumed the stream.
type Offer = rec tx opt wchan arr byte, rx opt rchan arr byte

type Open = rec upload bool, reply wchan Offer, done rchan bool

const FETCH_SLOT int = 17
const GET byte = 48
const PUT byte = 49
const OFFSET byte = 50
const COMMIT byte = 52
const RETAINED byte = 53
const DESCRIPTOR byte = 54
const END byte = 55
const MISSING byte = 56
const FULL byte = 58
const BUSY byte = 59
const CHUNK int = 16384
const TIMEOUT Duration = 120sec

-- QUIC detects a lost connection while the provider verifies or syncs
-- before replying. Once the first reply byte arrives the idle timer
-- bounds gaps in the control frame, independently of object size.
fn beginput r ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin -> arr byte = {
  var body = arr 96 byte
  store body 0 pin.id
  store body 32 pin.descriptor
  if !std.ap.writeframeuntil stream PUT body (monotime () + TIMEOUT) then return copy ""
  r.deadline = 0
  std.ap.readframe r stream
}

-- A surviving prefix may end at any payload byte.
fn offset frame str, size int -> int = {
  if frame.len != 9 || frame[0] != OFFSET then return -1
  let n = std.quic.crypto.paddedword frame 1
  if size < 0 || n > u64 size then return -1
  int n
}

fn retained frame str, id std.fs.Digest -> bool = frame.len == 33 && frame[0] == RETAINED && std.ap.equal frame[1..33] id

fn terminal frame str -> blobs.Status = {
  if frame.len == 0 then return blobs.Unavailable
  if frame.len != 1 then return blobs.Integrity
  if frame[0] == FULL then return blobs.Full
  if frame[0] == BUSY then return blobs.Busy
  if frame[0] == MISSING then return blobs.Unavailable
  blobs.Integrity
}

-- A terminal frame may be split and may arrive while a write is blocked.
fn pollerror r ref std.ap.Reader, stream ref std.quic.Stream, stopped bool -> blobs.Status = {
  if r.begin == r.end then {
    let result = std.quic.read stream
    if result.status == std.quic.Again then {
      if !stopped then return blobs.Ok
    } else {
      if result.status != std.quic.Ok then return blobs.Unavailable
      for i in 0..result.bytes.len { r.pending[i] = result.bytes[i] }
      r.begin = 0
      r.end = result.bytes.len
    }
  }
  r.deadline = monotime () + TIMEOUT
  var reply = arr 5 byte
  if !std.ap.take r stream reply then return blobs.Unavailable
  if reply[0] != 0 || reply[1] != 0 || reply[2] != 0 || reply[3] != 1 then return blobs.Integrity
  terminal reply[4..5]
}

fn sendchunk reader ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin, pos int, n int -> blobs.Status = {
  var buf = arr CHUNK byte
  if n < 1 || n > CHUNK then return blobs.Bounds
  let read = blobs.read pin pos buf[0..n]
  if read != blobs.Ok then return read
  var used = 0
  var deadline = monotime () + TIMEOUT
  while used < n {
    use std.quic
    let end = if n - used < 2048 then n else used + 2048
    let status = quic.write stream buf[used..end]
    if status == quic.Ok then {
      used = end
      deadline = monotime () + TIMEOUT
    } else {
      let failure = pollerror reader stream (status == quic.StreamReset || status == quic.Eof)
      if failure != blobs.Ok then return failure
      if status != quic.Again || monotime () >= deadline then return blobs.Unavailable
    }
  }
  pollerror reader stream false
}

fn readfailure r ref std.ap.Reader -> blobs.Status = if r.malformed then blobs.Integrity else blobs.Unavailable

-- The record stage is shared with regular file writers. Hold it only while
-- copying verified local bytes, with no channel operations in between.
fn retain bytes str, pin ref blobs.Pin -> blobs.Status = {
  if bytes.len != load int pin.descriptor 8 || !blobs.same (sha256 bytes) pin.descriptor[32..64] then return blobs.Integrity
  let start = blobs.begin bytes.len
  if start != blobs.Ok then return start
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos > blobs.CHUNK then pos + blobs.CHUNK else bytes.len
    let wrote = blobs.append bytes[pos..end]
    if wrote != blobs.Ok then {
      blobs.discard ()
      return wrote
    }
    pos = end
  }
  let sealed = blobs.seal (load int pin.descriptor 16) (load int pin.descriptor 24)
  if sealed.status != blobs.Ok then {
    blobs.discard ()
    return sealed.status
  }
  if blobs.same sealed.pin.id pin.id then blobs.Ok else blobs.Integrity
}

fn upload stream ref std.quic.Stream, pin ref blobs.Pin -> blobs.Status = {
  var r = std.ap.Reader { idle = TIMEOUT }
  let answer = beginput r stream pin
  if answer.len == 0 then return readfailure r
  if retained answer pin.id then return blobs.Ok
  let start = offset answer (load int pin.descriptor 8)
  if start < 0 then return terminal answer
  finishput r stream pin start
}

-- Before DESCRIPTOR the provider verifies the immutable file. QUIC
-- detects connection loss while this disk read runs.
fn fetch stream ref std.quic.Stream, id std.fs.Digest -> blobs.Status = {
  use std.ap
  var r = ap.Reader { deadline = monotime () + TIMEOUT, idle = TIMEOUT }
  if !ap.writeframeuntil stream GET id r.deadline then return blobs.Unavailable
  r.deadline = 0
  let header = ap.readframe r stream
  if header.len == 0 then return readfailure r
  if header.len == 1 then return terminal header
  if header.len != 65 || header[0] != DESCRIPTOR then return blobs.Integrity
  let d = header[1..65]
  if !ap.equal (sha256 d) id || !ap.equal d[0..8] "GRDNBLB1" then return blobs.Integrity
  let size = load int d 8
  if size < 0 then return blobs.Bounds
  if size > blobs.CAPACITY - blobs.HEADER then return blobs.Full
  let cleared = recordadopt FETCH_SLOT 0
  if cleared < 0 then return blobs.failure cleared
  var pos = 0
  var buf = arr CHUNK byte
  while pos < size {
    let n = if size - pos < CHUNK then size - pos else CHUNK
    r.deadline = monotime () + TIMEOUT
    if !ap.take r stream buf[0..n] then {
      let _ = recordadopt FETCH_SLOT 0
      return readfailure r
    }
    let appended = recordedit FETCH_SLOT (blobs.HEADER + pos) buf[0..n]
    if appended < 0 then {
      let _ = recordadopt FETCH_SLOT 0
      return blobs.failure appended
    }
    pos = pos + n
  }
  r.deadline = monotime () + TIMEOUT
  let end = ap.readframe r stream
  if end.len == 0 then {
    let _ = recordadopt FETCH_SLOT 0
    return readfailure r
  }
  if end.len != 33 || end[0] != END || !ap.equal end[1..33] id then {
    let _ = recordadopt FETCH_SLOT 0
    return blobs.Integrity
  }
  let ready = blobs.adopt FETCH_SLOT size
  if ready != blobs.Ok then {
    let _ = recordadopt FETCH_SLOT 0
    return ready
  }
  (blobs.finishchecked (load int d 16) (load int d 24) true id).status
}

fn finishput reader ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin, start int -> blobs.Status = {
  let size = load int pin.descriptor 8
  if start < 0 || start > size then return blobs.Bounds
  var pos = start
  while pos < size {
    let n = if size - pos < CHUNK then size - pos else CHUNK
    let sent = sendchunk reader stream pin pos n
    if sent != blobs.Ok then return sent
    pos = pos + n
  }
  if !std.ap.writeframeuntil stream COMMIT "" (monotime () + TIMEOUT) then return pollerror reader stream true
  reader.deadline = 0
  let answer = std.ap.readframe reader stream
  if answer.len == 0 then return readfailure reader
  if retained answer pin.id then blobs.Ok else terminal answer
}
