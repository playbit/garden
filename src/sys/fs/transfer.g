-- Whole-blob transfers on a certificate-verified garden-blob/1 stream.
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
const TIMEOUT int = 120000000000

fn beginput stream ref std.quic.Stream, pin ref blobs.Pin, deadline int -> bool = {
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

fn sendchunk stream ref std.quic.Stream, pin ref blobs.Pin, pos int, n int, deadline int -> bool = {
  var buf = arr 16384 byte
  if n < 1 || n > CHUNK then return false
  if blobs.read pin pos buf[0..n] != blobs.Ok then return false
  std.ap.writeframeuntil stream DATA buf[0..n] deadline
}

fn readfailure r ref std.ap.Reader -> blobs.Status = if r.malformed then blobs.Integrity else blobs.Unavailable

fn fetch stream ref std.quic.Stream, id std.fs.Digest -> blobs.Status = {
  var r = std.ap.Reader { deadline = clock () + TIMEOUT }
  if !std.ap.writeframeuntil stream GET id r.deadline then return blobs.Unavailable
  let header = std.ap.readframe r stream
  if header.len == 0 then return readfailure r
  if header.len == 1 && header[0] == MISSING then return blobs.Unavailable
  if header.len != 65 || header[0] != DESCRIPTOR then return blobs.Integrity
  let d = header[1..65]
  if !std.ap.equal (sha256 d) id || !std.ap.equal d[0..8] "GRDNBLB1" then return blobs.Integrity
  let size = load int d 8
  if size < 0 || size > MAX then return blobs.Bounds
  let status = blobs.begin size
  if status != blobs.Ok then return status
  var pos = 0
  while pos < size {
    let data = std.ap.readframe r stream
    if data.len == 0 then {
      blobs.discard ()
      return readfailure r
    }
    let n = if size - pos < CHUNK then size - pos else CHUNK
    if data.len != n + 1 || data[0] != DATA then {
      blobs.discard ()
      return blobs.Integrity
    }
    let appended = blobs.append data[1..n + 1]
    if appended != blobs.Ok then {
      blobs.discard ()
      return appended
    }
    pos = pos + n
  }
  let end = std.ap.readframe r stream
  if end.len == 0 then {
    blobs.discard ()
    return readfailure r
  }
  let extent, digest = recordhash "" blobs.HEADER size
  if end.len != 33 || end[0] != END || !std.ap.equal end[1..33] id || extent != blobs.HEADER + size || !std.ap.equal digest d[32..64] then {
    blobs.discard ()
    return blobs.Integrity
  }
  let sealed = blobs.seal (load int d 16) (load int d 24)
  if sealed.status != blobs.Ok then {
    blobs.discard ()
    return sealed.status
  }
  if !std.ap.equal sealed.pin.id id then return blobs.Integrity
  blobs.Ok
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
