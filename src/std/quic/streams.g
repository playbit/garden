-- RFC 9000 sections 2-4 and 19. The AP needs control, three topics and an upload.
-- HTTP/3 reserves the four peer slots for unidirectional streams.
const LOCAL int = 5

const SLOTS int = LOCAL + 4

-- Receive bytes stay in the reorder ring until the caller reads them.
-- Unsent bytes stay in tx until next copies them into a recovery frame.
-- Each sent frame keeps one end offset until the contiguous ACK passes it.
-- The ring matches recovery's 128 packet slots, with 1024 stream bytes per frame.
-- STREAM type, largest id and offset, two-byte length and half a full Write.
const FRAME_MAX int = 1 + 8 + 8 + 2 + 1024

-- Keep the receive rings out of State. Opening and closing a connection
-- copies State on the native stack. Only bytes marked in the stream's
-- fresh bitmap are readable when a connection or stream slot is reused.
const CONNECTIONS int = 4

const RXWINDOW int = 262144
const RXDATA int = 4 * RXWINDOW
const BITMAP int = RXWINDOW / 8
const CREDIT int = 16384

type Receive = rec bytes arr RXWINDOW byte, seen arr BITMAP byte

global received arr CONNECTIONS arr SLOTS Receive

const MAXIMUM int = 0x3fffffffffffffff
const MAXSTREAMS int = 0x1000000000000000

type Stream = rec
  used bool,
  attached bool,
  detached bool,
  id int,
  base int,
  highest int,
  rxlimit int,
  final int,
  canceled bool,
  peerreset bool,
  stopsent bool,
  tx arr 8192 byte,
  ends arr 128 int,
  firstframe int,
  nframes int,
  acked int,
  offered int,
  written int,
  txlimit int,
  fin bool,
  finsent bool,
  finacked bool,
  resetting bool,
  resetsent bool,
  resetacked bool,
  error int

type State = rec
  bank int,
  slots arr SLOTS Stream,
  uniopened int,
  unireceived int,
  unipeerlimit int,
  uniremotemax int,
  unicredit int,
  unidata int,
  localopen int,
  remoteopen int,
  remotemax int,
  remotecredit int,
  peerstreams int,
  bidilocal int,
  bidiremote int,
  sendlimit int,
  sentbytes int,
  recvlimit int,
  recvcredit int,
  recvbytes int,
  cursor int

fn init s ref State = {
  s = State { bank = s.bank }
  limits s
}

-- A new transport already cleared the slots. Initializing them again
-- would put another full stream table on the native stack during dial.
fn limits s ref State = {
  s.remotemax = 4
  s.remotecredit = 4
  s.recvlimit = RXDATA
  s.recvcredit = RXDATA
}

fn configure s ref State, maxdata int, bidilocal int, bidiremote int, maxstreams int = {
  assert maxdata >= 0 && maxdata <= MAXIMUM && bidilocal >= 0 && bidilocal <= MAXIMUM && bidiremote >= 0 && bidiremote <= MAXIMUM && maxstreams >= 0 && maxstreams <= MAXSTREAMS
  s.sendlimit = maxdata
  s.bidilocal = bidilocal
  s.bidiremote = bidiremote
  s.peerstreams = maxstreams
}

fn minimum a int, b int -> int = if a < b then a else b
fn maximum a int, b int -> int = if a > b then a else b

fn allocate s ref State, id int -> int = {
  let first = if id % 2 == 0 then 0 else LOCAL
  let end = if first == 0 then LOCAL else s.slots.len
  for i in first..end {
    if !s.slots[i].used then {
      received[s.bank][i].seen = arr BITMAP byte
      s.slots[i] = Stream { used = true, attached = id % 2 == 0, id = id, final = (if id % 4 == 2 then 0 else -1), finacked = id % 4 == 3, finsent = id % 4 == 3, fin = id % 4 == 3, rxlimit = RXWINDOW, txlimit = (if id % 4 == 2 then s.unidata else if first == 0 then s.bidiremote else s.bidilocal) }
      return i
    }
  }
  -1
}

fn open s ref State -> int = {
  if s.localopen >= s.peerstreams then return -1
  let i = allocate s (s.localopen * 4)
  if i >= 0 then s.localopen = s.localopen + 1
  i
}

fn openuni s ref State -> int = {
  if s.uniopened >= s.unipeerlimit then return -1
  let index = allocate s (s.uniopened * 4 + 2)
  if index >= 0 then s.uniopened = s.uniopened + 1
  index
}

fn accept s ref State -> int = acceptfrom s 1

fn pendingfrom s ref State, kind int -> int = {
  var index = -1
  for i in LOCAL..s.slots.len {
    let p = ref s.slots[i]
    if p.used && p.id % 4 == kind && !p.attached && !p.detached then {
      if index < 0 || p.id < s.slots[index].id then index = i
    }
  }
  index
}

fn acceptfrom s ref State, kind int -> int = {
  let index = pendingfrom s kind
  if index >= 0 then s.slots[index].attached = true
  index
}

fn locate s ref State, id int -> int = {
  for i in 0..s.slots.len { if s.slots[i].used && s.slots[i].id == id then return i }
  -1
}

-- A retired stream is -1. Other negative results encode a wire error.
-- MAX_STREAMS increases only when a physical slot is released.
fn inbound s ref State, kind int, id int -> int = {
  let ordinal = id / 4
  if id % 4 == 2 then {
    if kind != 5 && kind != 17 || ordinal >= s.uniopened then return -errors.STREAM_STATE
    return locate s id
  }
  if id % 4 == 3 then {
    if kind == 5 || kind == 17 then return -errors.STREAM_STATE
    if ordinal >= s.uniremotemax then return -errors.STREAM_LIMIT
    while s.unireceived <= ordinal {
      assert allocate s (s.unireceived * 4 + 3) >= 0
      s.unireceived = s.unireceived + 1
    }
    return locate s id
  }
  if id % 4 == 0 then {
    if ordinal >= s.localopen then return -errors.STREAM_STATE
  } else {
    if ordinal >= s.remotemax then return -errors.STREAM_LIMIT
    while s.remoteopen <= ordinal {
      assert allocate s (s.remoteopen * 4 + 1) >= 0
      s.remoteopen = s.remoteopen + 1
    }
  }
  locate s id
}

fn active s ref State, index int -> bool = index >= 0 && index < s.slots.len && s.slots[index].used && s.slots[index].attached

fn present bitmap str, off int -> bool = {
  let n = off % RXWINDOW
  bitmap[n / 8] & byte 1 << byte (n % 8) != 0
}

fn mark bitmap view byte, off int, value bool = {
  let n = off % RXWINDOW
  let bit = byte 1 << byte (n % 8)
  if value then bitmap[n / 8] = bitmap[n / 8] | bit else bitmap[n / 8] = bitmap[n / 8] & (255 ^ bit)
}

fn senddone p ref Stream -> bool = p.resetacked || p.finacked && p.acked == p.written

fn collect s ref State, index int = {
  let p = ref s.slots[index]
  if p.detached && senddone p && p.final >= 0 && p.base == p.final then {
    if p.id % 4 == 1 then s.remotecredit = minimum MAXSTREAMS (s.remotecredit + 1)
    if p.id % 4 == 3 then s.unicredit = minimum MAXSTREAMS (s.unicredit + 1)
    p.used = false
  }
}

fn sendstatus s ref State, index int -> Status = {
  if !active s index then return Invalid
  let p = ref s.slots[index]
  if p.id % 4 == 3 then return Invalid
  if p.resetting then return StreamReset
  if p.fin then return Eof
  Ok
}

fn write s ref State, index int, data str -> Status = {
  if data.len == 0 || data.len > 2048 then return Invalid
  let state = sendstatus s index
  if state != Ok then return state
  let p = ref s.slots[index]
  if data.len > p.tx.len - (p.written - p.offered) || data.len > MAXIMUM - p.written then return Again
  let start = p.written % p.tx.len
  let first = minimum data.len (p.tx.len - start)
  blit p.tx[start..start + first] data[0..first]
  if first < data.len then blit p.tx[0..data.len - first] data[first..data.len]
  p.written = p.written + data.len
  Ok
}

fn finish s ref State, index int -> Status = {
  if !active s index then return Invalid
  let p = ref s.slots[index]
  if p.id % 4 == 3 then return Invalid
  if p.resetting then return StreamReset
  p.fin = true
  Ok
}

-- Consumed bytes return connection credit, including bytes discarded
-- after local cancellation and unused gaps covered by RESET's final size.
fn consume s ref State, index int, end int = {
  let p = ref s.slots[index]
  let count = end - p.base
  assert count >= 0
  s.recvcredit = minimum MAXIMUM (s.recvcredit + count)
  p.base = end
}

fn read s ref State, index int -> Result = {
  if !active s index then return Result { status = Invalid }
  let p = ref s.slots[index]
  if p.id % 4 == 2 then return Result { status = Invalid }
  if p.canceled || p.peerreset then return Result { status = StreamReset }
  let rx = ref received[s.bank][index]
  var b = arr 2048 byte
  var n = 0
  while n < b.len && p.base + n < p.highest && present rx.seen (p.base + n) {
    b[n] = rx.bytes[(p.base + n) % RXWINDOW]
    mark rx.seen (p.base + n) false
    n = n + 1
  }
  if n > 0 then {
    consume s index (p.base + n)
    return Result { Ok, copy b[0..n] }
  }
  Result { status = (if p.final == p.base then Eof else Again) }
}

fn abandon s ref State, index int = {
  let p = ref s.slots[index]
  p.canceled = true
  if !senddone p then p.resetting = true
  consume s index p.highest
}

fn reset s ref State, index int -> Status = {
  if !active s index then return Invalid
  abandon s index
  Ok
}

fn release s ref State, index int = {
  if !active s index then return
  let p = ref s.slots[index]
  p.attached = false
  p.detached = true
  p.canceled = true
  if !p.finsent && !senddone p then p.resetting = true
  consume s index p.highest
  collect s index
}

-- Take STREAM data, or a RESET's final size. A reset after every byte up
-- to the final size is consumed has nothing left to interrupt, so it is
-- ignored: RFC 9000 section 3.2, "Data Read".
fn incoming s ref State, index int, offset int, data str, fin bool, reset bool -> int = {
  if offset < 0 || data.len > MAXIMUM - offset then return errors.FRAME_ENCODING
  let end = offset + data.len
  let p = ref s.slots[index]
  if p.final >= 0 && (end > p.final || fin && end != p.final) || fin && end < p.highest then return errors.FINAL_SIZE
  if end > p.rxlimit then return errors.FLOW_CONTROL
  let growth = maximum 0 (end - p.highest)
  if growth > s.recvlimit - s.recvbytes then return errors.FLOW_CONTROL
  if reset && p.final == p.base then return 0
  let rx = ref received[s.bank][index]
  let start = minimum data.len (maximum 0 (p.base - offset))
  if !reset && !p.canceled && !p.peerreset then {
    for i in start..data.len {
      let pos = offset + i
      if present rx.seen pos && rx.bytes[pos % RXWINDOW] != data[i] then return errors.PROTOCOL_VIOLATION
    }
  }
  if fin then p.final = end
  s.recvbytes = s.recvbytes + growth
  p.highest = p.highest + growth
  if reset then p.peerreset = true
  if p.canceled || p.peerreset then {
    consume s index p.highest
    collect s index
    return 0
  }
  for i in start..data.len {
    let pos = offset + i
    let slot = pos % RXWINDOW
    rx.bytes[slot] = data[i]
    mark rx.seen pos true
  }
  0
}

-- cursor points immediately after the frame type in the decrypted
-- packet. Validate lengths even for late frames on retired streams.
fn frame s ref State, kind int, body str, cursor ref int -> int = {
  let first = packet.number body cursor
  if copy cursor < 0 then return errors.FRAME_ENCODING
  if kind == 16 then {
    s.sendlimit = maximum s.sendlimit first
    return 0
  }
  if kind == 18 || kind == 19 || kind == 22 || kind == 23 then {
    if first > MAXSTREAMS then return errors.FRAME_ENCODING
    if kind == 19 then s.unipeerlimit = maximum s.unipeerlimit first
    if kind == 18 then s.peerstreams = maximum s.peerstreams first
    return 0
  }
  if kind == 20 then return 0
  if kind != 4 && kind != 5 && (kind < 8 || kind > 15) && kind != 17 && kind != 21 then return errors.FRAME_ENCODING
  let index = inbound s kind first
  if index < -1 then return -index
  if kind >= 8 && kind <= 15 then {
    let off = if kind >= 12 then packet.number body cursor else 0
    let n = if kind % 4 >= 2 then packet.number body cursor else body.len - copy cursor
    if copy cursor < 0 || n > body.len - copy cursor || n > MAXIMUM - off then return errors.FRAME_ENCODING
    let start = copy cursor
    cursor = start + n
    if index < 0 then return 0
    return incoming s index off body[start..start + n] (kind % 2 == 1) false
  }
  let value = packet.number body cursor
  if copy cursor < 0 then return errors.FRAME_ENCODING
  if kind == 4 then {
    let end = packet.number body cursor
    if copy cursor < 0 then return errors.FRAME_ENCODING
    if index < 0 then return 0
    return incoming s index end "" true true
  }
  if index < 0 then return 0
  let p = ref s.slots[index]
  if kind == 5 && !p.resetting && !senddone p then {
    p.resetting = true
    p.error = value
  }
  if kind == 17 then p.txlimit = maximum p.txlimit value
  0
}

-- The packet engine retains exactly this encoding until ACK, loss or a
-- superseding frame. next commits the send offset and both flow limits
-- once. Retransmitting retained bytes never consumes flow credit again.
-- Batch returned credit while the peer has room. Other streams can
-- hold almost the entire connection window, even across resets.
fn next s ref State -> arr byte = {
  var b = arr FRAME_MAX byte
  var pos = 0
  if s.unicredit > s.uniremotemax then {
    s.uniremotemax = s.unicredit
    packet.put b pos 19
    packet.put b pos s.uniremotemax
    return copy b[0..pos]
  }
  if s.remotecredit > s.remotemax then {
    s.remotemax = s.remotecredit
    packet.put b pos 18
    packet.put b pos s.remotemax
    return copy b[0..pos]
  }
  let credit = s.recvcredit - s.recvlimit
  if credit >= CREDIT || credit > 0 && s.recvlimit - s.recvbytes <= RXWINDOW then {
    s.recvlimit = s.recvcredit
    packet.put b pos 16
    packet.put b pos s.recvlimit
    return copy b[0..pos]
  }
  for step in 0..s.slots.len {
    let i = (s.cursor + step) % s.slots.len
    let p = ref s.slots[i]
    if p.used then {
      if p.resetting && !p.resetsent then {
        packet.put b pos 4
        packet.put b pos p.id
        packet.put b pos p.error
        packet.put b pos p.offered
        p.resetsent = true
      } else if p.canceled && p.final < 0 && !p.stopsent then {
        packet.put b pos 5
        packet.put b pos p.id
        packet.put b pos 0
        p.stopsent = true
      } else if !p.canceled && p.final < 0 && minimum MAXIMUM (p.base + RXWINDOW) - p.rxlimit >= CREDIT then {
        p.rxlimit = minimum MAXIMUM (p.base + RXWINDOW)
        packet.put b pos 17
        packet.put b pos p.id
        packet.put b pos p.rxlimit
      } else if !p.resetting && !p.finsent then {
        let room = if p.nframes < p.ends.len then 1024 else 0
        let count = minimum room (minimum (p.written - p.offered) (minimum (p.txlimit - p.offered) (s.sendlimit - s.sentbytes)))
        let fin = p.fin && p.offered + count == p.written
        if count > 0 || fin then {
          packet.put b pos (if fin then 15 else 14)
          packet.put b pos p.id
          packet.put b pos p.offered
          packet.put b pos count
          let start = p.offered % p.tx.len
          let first = minimum count (p.tx.len - start)
          blit b[pos..pos + first] p.tx[start..start + first]
          if first < count then blit b[pos + first..pos + count] p.tx[0..count - first]
          pos = pos + count
          p.offered = p.offered + count
          if count > 0 then {
            p.ends[(p.firstframe + p.nframes) % p.ends.len] = p.offered
            p.nframes = p.nframes + 1
          }
          s.sentbytes = s.sentbytes + count
          p.finsent = fin
        }
      }
      if pos > 0 then {
        s.cursor = (i + 1) % s.slots.len
        return copy b[0..pos]
      }
    }
  }
  copy ""
}

-- The absolute end offsets are ordered in send order. A negative entry
-- marks a frame ACKed ahead of a gap. Its absolute value identifies the
-- same frame across retransmissions and wrap of the physical slots.
fn frameend p ref Stream, n int -> int = {
  let end = p.ends[(p.firstframe + n) % p.ends.len]
  if end < 0 then -end else end
}

fn frameslot p ref Stream, off int, end int -> int = {
  if p.nframes == 0 || off < p.acked || end <= off || end > p.offered then return -1
  var lo = 0
  var hi = p.nframes
  while lo < hi {
    let mid = (lo + hi) / 2
    if frameend p mid < end then lo = mid + 1 else hi = mid
  }
  if lo == p.nframes || frameend p lo != end || (if lo == 0 then p.acked else frameend p (lo - 1)) != off then return -1
  (p.firstframe + lo) % p.ends.len
}

fn acknowledge s ref State, frame str = {
  if frame.len == 0 then return
  let kind = int frame[0]
  if kind != 14 && kind != 15 && kind != 4 then return
  var pos = 1
  let index = locate s (packet.number frame pos)
  if index < 0 then return
  let p = ref s.slots[index]
  if kind == 4 then p.resetacked = true else {
    let off = packet.number frame pos
    let count = packet.number frame pos
    if pos < 0 || count != frame.len - pos || off > p.offered - count then return
    let slot = frameslot p off (off + count)
    if slot >= 0 then p.ends[slot] = -(off + count)
    while p.nframes > 0 && p.ends[p.firstframe] < 0 {
      p.acked = -p.ends[p.firstframe]
      p.firstframe = (p.firstframe + 1) % p.ends.len
      p.nframes = p.nframes - 1
    }
    if kind == 15 then p.finacked = true
  }
  collect s index
}

fn needed s ref State, frame str -> bool = {
  if frame.len == 0 then return false
  let kind = int frame[0]
  if kind != 4 && kind != 5 && kind != 14 && kind != 15 && kind != 16 && kind != 17 && kind != 18 && kind != 19 then return true
  var pos = 1
  let id = packet.number frame pos
  if kind == 16 then return id == s.recvlimit
  if kind == 19 then return id == s.uniremotemax
  if kind == 18 then return id == s.remotemax
  let index = locate s id
  if index < 0 then return false
  let p = ref s.slots[index]
  if kind == 4 then return !senddone p
  if kind == 5 then return p.final < 0 && !p.peerreset
  if kind == 17 then return p.final < 0 && !p.canceled && packet.number frame pos == p.rxlimit
  if p.resetting then return false
  let off = packet.number frame pos
  let count = packet.number frame pos
  if pos < 0 || count != frame.len - pos || off > p.offered - count then return false
  if kind == 15 && !p.finacked then return true
  let slot = frameslot p off (off + count)
  slot >= 0 && p.ends[slot] > 0
}
