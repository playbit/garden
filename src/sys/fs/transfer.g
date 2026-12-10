-- Uploads borrow a stream on the authenticated AP session until done. Reads
-- receive chunks with a u32 blobs.Status followed by body bytes. A status
-- alone ends the body, including a successfully verified end of stream.
type Offer = rec
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  base buffer 1024 byte,
  body opt rchan arr byte,
  status blobs.Status,
  epoch int

type Open = rec
  account arr 16 byte,
  upload bool,
  reply wchan Offer,
  done rchan bool,
  digest std.fs.Digest,
  size int,
  base buffer 1024 byte,
  epoch int

const FETCH_SLOT int = 17
const PUT byte = 49
const OFFSET byte = 50
const COMMIT byte = 52
const RETAINED byte = 53
const FULL byte = 58
const BUSY byte = 59
const CHUNK int = 16384
const TIMEOUT Duration = 120sec
const NO_DEADLINE MonoTime = 0

-- QUIC detects a lost connection while the provider verifies or syncs
-- before replying. Once the first reply byte arrives the idle timer
-- bounds gaps in the control frame, independently of object size.
-- The AP cell wrote the PUT frame header before granting this stream.
fn beginput r ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin -> arr byte = {
  var body = arr 96 byte
  store body 0 pin.id
  store body 32 pin.descriptor
  if !std.ap.writebytesuntil stream body (monotime () + TIMEOUT) then return copy ""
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

-- Check a refusal buffered with OFFSET before reading or sending object bytes.
fn sendrange reader ref std.ap.Reader, stream ref std.quic.Stream, start int, end int, read (fn int, view byte -> blobs.Status) -> blobs.Status = {
  if start < 0 || end < start then return blobs.Bounds
  if start < end && reader.begin != reader.end then {
    let failure = pollerror reader stream false
    if failure != blobs.Ok then return failure
  }
  var buf = arr CHUNK byte
  var pos = start
  while pos < end {
    let n = if end - pos < CHUNK then end - pos else CHUNK
    let got = read pos buf[0..n]
    if got != blobs.Ok then return got
    var used = 0
    var deadline = NO_DEADLINE
    while used < n {
      use std.quic
      let next = if n - used < 2048 then n else used + 2048
      let status = quic.write stream buf[used..next]
      if status == quic.Ok then {
        used = next
        deadline = 0
      } else {
        let failure = pollerror reader stream (status == quic.StreamReset || status == quic.Eof)
        if failure != blobs.Ok then return failure
        if status != quic.Again then return blobs.Unavailable
        let now = monotime ()
        if deadline == 0 then deadline = now + TIMEOUT else if now >= deadline then return blobs.Unavailable
      }
    }
    let failure = pollerror reader stream false
    if failure != blobs.Ok then return failure
    pos = pos + n
  }
  blobs.Ok
}

fn readfailure r ref std.ap.Reader -> blobs.Status = if r.malformed then blobs.Integrity else blobs.Unavailable

-- The record stage is shared with regular file writers. Hold it only while
-- copying verified local bytes, with no channel operations in between.
fn retain bytes str, pin ref blobs.Pin, sync bool -> blobs.Status = {
  if bytes.len != load int pin.descriptor 8 || !blobs.same (sha256 bytes) pin.descriptor[32..64] then return blobs.Integrity
  let start = blobs.begin bytes.len
  if start != blobs.Ok then return start
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos > blobs.CHUNK then pos + blobs.CHUNK else bytes.len
    let wrote = blobs.append bytes[pos..end]
    if wrote != blobs.Ok then {
      blobs.discardstage sync
      return wrote
    }
    pos = end
  }
  let sealed = blobs.finish (load int pin.descriptor 16) (load int pin.descriptor 24) sync
  if sealed.status != blobs.Ok then return sealed.status
  if blobs.same sealed.pin.id pin.id then blobs.Ok else blobs.Integrity
}

fn upload stream ref std.quic.Stream, pin ref blobs.Pin, read (fn int, view byte -> blobs.Status) -> blobs.Status = {
  var r = std.ap.Reader { idle = TIMEOUT }
  let answer = beginput r stream pin
  if answer.len == 0 then return readfailure r
  if retained answer pin.id then return blobs.Ok
  let start = offset answer (load int pin.descriptor 8)
  if start < 0 then return terminal answer
  finishput r stream pin start { pos dst => read pos dst }
}

fn finishput reader ref std.ap.Reader, stream ref std.quic.Stream, pin ref blobs.Pin, start int, read (fn int, view byte -> blobs.Status) -> blobs.Status = {
  let size = load int pin.descriptor 8
  if start < 0 || start > size then return blobs.Bounds
  let sent = sendrange reader stream start size { pos dst => read pos dst }
  if sent != blobs.Ok then return sent
  if !std.ap.writeframeuntil stream COMMIT "" (monotime () + TIMEOUT) then return pollerror reader stream true
  reader.deadline = 0
  let answer = std.ap.readframe reader stream
  if answer.len == 0 then return readfailure reader
  if retained answer pin.id then blobs.Ok else terminal answer
}

fn carrier digest std.fs.Digest, size int -> blobs.Pin = {
  let descriptor = std.fs.blobinfo size 0 0 digest
  blobs.Pin { sha256 descriptor, descriptor, false }
}

-- The provider returns the profile's read base with the descriptor. The
-- payload request names that same base so both objects come from one origin.
fn object port wchan Open, digest std.fs.Digest, size int, base str -> Offer = {
  let response, result = channel Offer 1
  let _, wait = channel bool
  if base.len <= 1024 then {
    var request = Open { reply = response, done = wait, digest = digest, size = size }
    for b in base { push request.base b }
    if send port request then if let offer = recv result then return offer
  }
  Offer { status = blobs.Unavailable }
}

-- Both transports fill bytes after the status and return zero at EOF or -2
-- for an invalid object. Other negative results mean unavailable.
fn chunk count int, bytes view byte -> arr byte = {
  let status = if count >= 0 then blobs.Ok else if count == -2 then blobs.Integrity else blobs.Unavailable
  store bytes 0 status
  let end = if count > 0 then 4 + count else 4
  copy bytes[0..end]
}

-- The public transfer worker and private filesystem reads can now fetch
-- concurrently. Only one operation may own edit slot 17 across a yield, and
-- a put in pieces owns it between its requests too: from its first piece
-- to its seal, with the tag its client chose for it, its position and the
-- time of its last piece here.
type Putting = rec
  open bool,
  tag u64,
  pos int,
  last MonoTime

global editing bool
global putting Putting

-- A put whose pieces stopped coming gives the slot up to whoever asks next.
const PUT_IDLE Duration = 10sec

-- Whether the draft is taken: by a fetch or a seal across its yields, or
-- by a put whose pieces still come.
fn taken -> bool = editing && !(putting.open && monotime () - putting.last >= PUT_IDLE)

fn acquire -> bool = {
  if taken () then return false
  if putting.open && recordadopt FETCH_SLOT 0 < 0 then return false
  putting = Putting { }
  editing = true
  true
}

fn release = { editing = false }

-- The exclusive fetch slot remains private across hash steps. Adopt it into
-- the shared publication stage only after the full descriptor verifies.
fn finishdraft size int, created int, modified int, expected str, live (fn -> bool) -> blobs.Result = {
  finishstored size created modified expected false "" { live () }
}

fn finishstored size int, created int, modified int, expected str, cached bool, origin str, live (fn -> bool) -> blobs.Result = {
  if !live () then return blobs.Result { status = blobs.Unavailable }
  if size == 0 && cached then {
    let d = std.fs.blobinfo 0 created modified (sha256 "")
    var pin = blobs.Pin { sha256 d, d, true }
    if expected.len != 0 && !blobs.same expected pin.id then return blobs.Result { status = blobs.Integrity }
    if origin.len != 0 then {
      let saved = cache.remember pin.id origin
      if saved != blobs.Ok then return blobs.Result { status = saved }
    }
    let public = shared.receipted (shared.receiptof pin.id)
    if public == std.fs.Ok then {
      let canonical = blobs.pin pin.id
      if canonical.status != blobs.Unavailable then return canonical
    } else if public != std.fs.Missing then return blobs.Result { status = blobs.Integrity }
    let old = blobs.verify (blobs.storage pin) pin.id
    if old.status == blobs.Ok then return blobs.Result { blobs.Ok, pin }
    if old.status != blobs.Unavailable then return old
    let ready = blobs.begin 0
    if ready != blobs.Ok then return blobs.Result { status = ready }
    return blobs.install pin true
  }
  if size == 0 then {
    let ready = blobs.begin 0
    if ready != blobs.Ok then return blobs.Result { status = ready }
    return blobs.finishchecked created modified true expected
  }
  let verified, retained = blobs.preparestored FETCH_SLOT size created modified cached { live () }
  if verified.status != blobs.Ok then return verified
  if expected.len != 0 && !blobs.same expected verified.pin.id then return blobs.Result { status = blobs.Integrity }
  if !live () then return blobs.Result { status = blobs.Unavailable }
  if cached && origin.len != 0 then {
    let saved = cache.remember verified.pin.id origin
    if saved != blobs.Ok then return blobs.Result { status = saved }
  }
  if retained then return verified
  let ready = blobs.adopt FETCH_SLOT size
  if ready != blobs.Ok then return blobs.Result { status = ready }
  blobs.install verified.pin true
}

-- A public blob: its descriptor's two times are zero. With put at least
-- zero nothing is fetched: the draft holds a put's put bytes already, and
-- the result names the blob they make.
fn fetchpublic port opt wchan Open, id std.fs.Digest, base str, put int -> blobs.Result = fetchlive port id base true put {
  true
}

-- With public, only a public blob is fetched: the descriptor is judged
-- before its body is asked for. A put has had the draft since its first
-- piece, and gives it up here as a fetch does.
fn fetchlive port opt wchan Open, id std.fs.Digest, base str, public bool, put int, live (fn -> bool) -> blobs.Result = {
  if put < 0 && !acquire () then return blobs.Result { status = blobs.Busy }
  let result = fetch port id base public put { live () }
  let cleared = recordadopt FETCH_SLOT 0
  release ()
  if cleared < 0 then return blobs.Result { status = blobs.failure cleared }
  result
}

-- A draft with its body in it: the body's size and the blob's two times.
type Fetched = rec
  status blobs.Status,
  size int,
  created int,
  modified int,
  base buffer 1024 byte

-- The seal of a fetched body and of a put's is this one call: its hash
-- yields, so each place that calls it carries its own copy of the code.
fn fetch port opt wchan Open, id std.fs.Digest, base str, public bool, put int, live (fn -> bool) -> blobs.Result = {
  var got = Fetched { size = put }
  if put < 0 then {
    if let provider = port then got = receive provider id base public {
      live ()
    } else got.status = blobs.Unavailable
  }
  if got.status != blobs.Ok then return blobs.Result { status = got.status }
  finishstored got.size got.created got.modified (if put < 0 then id[0..32] else id[0..0]) public got.base {
    live ()
  }
}

-- A profile can move to a new read base. Resolve the descriptor once
-- there and bind the payload to that answer. Only a full verification
-- replaces the old receipt.
fn receive port wchan Open, id std.fs.Digest, base str, public bool, live (fn -> bool) -> Fetched = {
  if !live () then return Fetched { status = blobs.Unavailable }
  var meta = object (clone port) id blobs.HEADER base
  let retrybase = meta.status == blobs.Unavailable && base.len != 0
  if retrybase then meta = object (clone port) id blobs.HEADER ""
  if meta.status != blobs.Ok then return Fetched { status = meta.status }
  if meta.base.len == 0 || !retrybase && base.len != 0 && !blobs.same base meta.base then return Fetched { status = blobs.Integrity }
  var d = arr 64 byte
  if let input = meta.body then {
    let read = receivebody input d.len { pos bytes =>
      for i in 0..bytes.len { d[pos + i] = bytes[i] }
      blobs.Ok
    }
    if read != blobs.Ok then return Fetched { status = read }
  } else return Fetched { status = blobs.Unavailable }
  if !blobs.same (sha256 d) id || !blobs.same d[0..8] "GRDNBLB1" then return Fetched { status = blobs.Integrity }
  let size = load int d 8
  if size < 0 then return Fetched { status = blobs.Integrity }
  if size > blobs.CAPACITY - blobs.HEADER then return Fetched { status = blobs.Full }
  if public && (load int d 16 != 0 || load int d 24 != 0) then return Fetched { status = blobs.Integrity }
  let digest = try decode std.fs.Digest d[32..64]
  if !live () then return Fetched { status = blobs.Unavailable }
  var data = object port digest size meta.base
  if data.status != blobs.Ok then return Fetched { status = data.status }
  if !blobs.same meta.base data.base then return Fetched { status = blobs.Integrity }
  if let input = data.body then {
    let cleared = recordadopt FETCH_SLOT 0
    if cleared < 0 then return Fetched { status = blobs.failure cleared }
    let read = receivebody input size { pos bytes =>
      if !live () then return blobs.Unavailable
      let appended = recordedit FETCH_SLOT (blobs.HEADER + pos) bytes
      if appended < 0 then blobs.failure appended else blobs.Ok
    }
    return Fetched { read, size, load int d 16, load int d 24, meta.base }
  }
  Fetched { status = blobs.Unavailable }
}

fn receivebody input rchan arr byte, size int, append (fn int, str -> blobs.Status) -> blobs.Status = {
  var pos = 0
  for message in input {
    if message.len < 4 then return blobs.Integrity
    if let status = decode blobs.Status message[0..4] then {
      if status != blobs.Ok then return if message.len == 4 then status else blobs.Integrity
    } else return blobs.Integrity
    let n = message.len - 4
    if n == 0 then return if pos == size then blobs.Ok else blobs.Integrity
    if n > size - pos then return blobs.Integrity
    let written = append pos message[4..message.len]
    if written != blobs.Ok then return written
    pos = pos + n
  }
  blobs.Unavailable
}
