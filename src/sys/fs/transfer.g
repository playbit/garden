-- Whole-blob transfers on a certificate-verified garden-blob/1 stream.
-- The account owner opens only the configured public retained provider.
-- Keep the connection alive until the filesystem has consumed the stream.
type Offer = rec tx opt wchan arr byte, rx opt rchan arr byte

type Open = rec upload bool, reply wchan Offer, done rchan bool

const GET byte = 48
const PUT byte = 49
const OFFSET byte = 50
const DATA byte = 51
const COMMIT byte = 52
const RETAINED byte = 53
const DESCRIPTOR byte = 54
const END byte = 55
const MISSING byte = 56
const CHUNK int = 16384
const MAX int = 4194304
const TIMEOUT Duration = 120sec

fn beginput stream ref std.quic.Stream, pin ref blobs.Pin, deadline MonoTime -> bool = {
  var body = arr 96 byte
  store body 0 pin.id
  store body 32 pin.descriptor
  std.ap.writeframeuntil stream PUT body deadline
}

-- A reconnect may return any complete prefix. Subsequent offsets must
-- advance by the exact number of bytes sent on this stream.
fn offset frame str, size int -> int = {
  if frame.len != 9 || frame[0] != OFFSET then return -1
  let n = std.quic.crypto.paddedword frame 1
  if size < 0 || size > MAX || n > u64 size then return -1
  let pos = int n
  if pos != size && pos % CHUNK != 0 then return -1
  pos
}

fn retained frame str, id std.fs.Digest -> bool = frame.len == 33 && frame[0] == RETAINED && std.ap.equal frame[1..33] id

fn sendchunk stream ref std.quic.Stream, pin ref blobs.Pin, pos int, n int, deadline MonoTime -> bool = {
  var buf = arr 16384 byte
  if n < 1 || n > CHUNK then return false
  if blobs.read pin pos buf[0..n] != blobs.Ok then return false
  std.ap.writeframeuntil stream DATA buf[0..n] deadline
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

fn receive r ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin, bytes view byte -> blobs.Status = {
  var pos = 0
  while pos < bytes.len {
    let data = std.ap.readframe r stream
    if data.len == 0 then return readfailure r
    let n = if bytes.len - pos < CHUNK then bytes.len - pos else CHUNK
    if data.len != n + 1 || data[0] != DATA then return blobs.Integrity
    for i in 0..n { bytes[pos + i] = data[i + 1] }
    pos = pos + n
  }
  let end = std.ap.readframe r stream
  if end.len == 0 then return readfailure r
  if end.len != 33 || end[0] != END || !std.ap.equal end[1..33] pin.id then return blobs.Integrity
  retain bytes pin
}

fn fetch stream ref std.quic.Stream, id std.fs.Digest -> blobs.Status = {
  use std.ap
  var r = ap.Reader { deadline = monotime () + TIMEOUT }
  if !ap.writeframeuntil stream GET id r.deadline then return blobs.Unavailable
  let header = ap.readframe r stream
  if header.len == 0 then return readfailure r
  if header.len == 1 && header[0] == MISSING then return blobs.Unavailable
  if header.len != 65 || header[0] != DESCRIPTOR then return blobs.Integrity
  let d = header[1..65]
  if !ap.equal (sha256 d) id || !ap.equal d[0..8] "GRDNBLB1" then return blobs.Integrity
  let size = load int d 8
  if size < 0 || size > MAX then return blobs.Bounds
  var pin = blobs.Pin { id, try decode std.fs.BlobInfo d }
  let pages = if size == 0 then 1 else (size + 4095) / 4096
  if let mem = memcreate (pages * 4096) then if let bytes = map mem then {
    return receive r stream pin bytes[0..size]
  }
  blobs.Full
}

fn upload stream ref std.quic.Stream, pin ref blobs.Pin -> bool = {
  var r = std.ap.Reader { deadline = monotime () + TIMEOUT }
  let size = load int pin.descriptor 8
  if size < 0 || size > MAX || !beginput stream pin r.deadline then return false
  let answer = std.ap.readframe r stream
  if retained answer pin.id then return true
  let start = offset answer size
  start >= 0 && finishput r stream pin start
}

fn finishput reader ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin, start int -> bool = {
  let size = load int pin.descriptor 8
  var pos = start
  while pos < size {
    let n = if size - pos < CHUNK then size - pos else CHUNK
    if !sendchunk stream pin pos n reader.deadline then return false
    pos = pos + n
    if offset (std.ap.readframe reader stream) size != pos then return false
  }
  std.ap.writeframeuntil stream COMMIT "" reader.deadline && retained (std.ap.readframe reader stream) pin.id
}
