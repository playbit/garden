-- RFC 9000 sections 2-4 and 19. Four local and four peer bidi streams.
-- The receive map holds arbitrary reorder within the advertised window;
-- the send map permits range ACKs to arrive in any order. Both rings
-- count absolute offsets and reuse a slot only after delivery or ACK.
const WINDOW int = 8192

const MAXIMUM int = 0x3fffffffffffffff
const MAXSTREAMS int = 0x1000000000000000

type Stream = rec
  used bool,
  attached bool,
  detached bool,
  id int,
  rx arr 8192 byte,
  seen arr 1024 byte,
  base int,
  highest int,
  rxlimit int,
  final int,
  canceled bool,
  peerreset bool,
  stopsent bool,
  tx arr 8192 byte,
  received arr 1024 byte,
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
  slots arr 8 Stream,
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
  s = State { remotemax = 4, remotecredit = 4, recvlimit = 65536, recvcredit = 65536 }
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
  let first = if id % 4 == 0 then 0 else 4
  for i in first..first + 4 {
    if !s.slots[i].used then {
      s.slots[i] = Stream { used = true, attached = first == 0, id = id, final = -1, rxlimit = WINDOW, txlimit = (if first == 0 then s.bidiremote else s.bidilocal) }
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

fn accept s ref State -> int = {
  var index = -1
  for i in 4..8 {
    let p = ref s.slots[i]
    if p.used && !p.attached && !p.detached then {
      if index < 0 || p.id < s.slots[index].id then index = i
    }
  }
  if index >= 0 then s.slots[index].attached = true
  index
}

fn locate s ref State, id int -> int = {
  for i in 0..8 { if s.slots[i].used && s.slots[i].id == id then return i }
  -1
}

-- A retired stream is -1. Other negative results encode a wire error.
-- MAX_STREAMS increases only when a physical slot is released.
fn inbound s ref State, kind int, id int -> int = {
  let ordinal = id / 4
  if id % 4 == 2 then return -errors.STREAM_STATE
  if id % 4 == 3 then {
    if kind == 5 || kind == 17 then return -errors.STREAM_STATE
    return -errors.STREAM_LIMIT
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

fn active s ref State, index int -> bool = index >= 0 && index < 8 && s.slots[index].used && s.slots[index].attached

fn present bitmap str, off int -> bool = {
  let n = off % WINDOW
  bitmap[n / 8] & byte 1 << byte (n % 8) != 0
}

fn mark bitmap view byte, off int, value bool = {
  let n = off % WINDOW
  let bit = byte 1 << byte (n % 8)
  if value then bitmap[n / 8] = bitmap[n / 8] | bit else bitmap[n / 8] = bitmap[n / 8] & (255 ^ bit)
}

fn senddone p ref Stream -> bool = p.resetacked || p.finacked && p.acked == p.written

fn collect s ref State, index int = {
  let p = ref s.slots[index]
  if p.detached && senddone p && p.final >= 0 && p.base == p.final then {
    if p.id % 4 == 1 then s.remotecredit = minimum MAXSTREAMS (s.remotecredit + 1)
    p.used = false
  }
}

fn write s ref State, index int, data str -> Status = {
  if !active s index || data.len == 0 || data.len > 2048 then return Invalid
  let p = ref s.slots[index]
  if p.resetting then return StreamReset
  if p.fin then return Eof
  if data.len > WINDOW - (p.written - p.acked) || data.len > MAXIMUM - p.written then return Again
  for i in 0..data.len { p.tx[(p.written + i) % WINDOW] = data[i] }
  p.written = p.written + data.len
  Ok
}

fn finish s ref State, index int -> Status = {
  if !active s index then return Invalid
  let p = ref s.slots[index]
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
  if p.canceled || p.peerreset then return Result { status = StreamReset }
  var b = arr 2048 byte
  var n = 0
  while n < b.len && p.base + n < p.highest && present p.seen (p.base + n) {
    b[n] = p.rx[(p.base + n) % WINDOW]
    mark p.seen (p.base + n) false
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

fn incoming s ref State, index int, offset int, data str, fin bool, reset bool -> int = {
  if offset < 0 || data.len > MAXIMUM - offset then return errors.FRAME_ENCODING
  let end = offset + data.len
  let p = ref s.slots[index]
  if p.final >= 0 && (end > p.final || fin && end != p.final) || fin && end < p.highest then return errors.FINAL_SIZE
  if end > p.rxlimit then return errors.FLOW_CONTROL
  let growth = maximum 0 (end - p.highest)
  if growth > s.recvlimit - s.recvbytes then return errors.FLOW_CONTROL
  let start = minimum data.len (maximum 0 (p.base - offset))
  if !reset && !p.canceled && !p.peerreset then {
    for i in start..data.len {
      let pos = offset + i
      if present p.seen pos && p.rx[pos % WINDOW] != data[i] then return errors.PROTOCOL_VIOLATION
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
    let slot = pos % WINDOW
    p.rx[slot] = data[i]
    mark p.seen pos true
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
fn next s ref State -> arr byte = {
  var b = arr 950 byte
  var pos = 0
  if s.remotecredit > s.remotemax then {
    s.remotemax = s.remotecredit
    packet.put b pos 18
    packet.put b pos s.remotemax
    return copy b[0..pos]
  }
  if s.recvcredit - s.recvlimit >= 2048 then {
    s.recvlimit = s.recvcredit
    packet.put b pos 16
    packet.put b pos s.recvlimit
    return copy b[0..pos]
  }
  for step in 0..8 {
    let i = (s.cursor + step) % 8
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
      } else if !p.canceled && p.final < 0 && minimum MAXIMUM (p.base + WINDOW) - p.rxlimit >= 2048 then {
        p.rxlimit = minimum MAXIMUM (p.base + WINDOW)
        packet.put b pos 17
        packet.put b pos p.id
        packet.put b pos p.rxlimit
      } else if !p.resetting && !p.finsent then {
        let count = minimum 924 (minimum (p.written - p.offered) (minimum (p.txlimit - p.offered) (s.sendlimit - s.sentbytes)))
        let fin = p.fin && p.offered + count == p.written
        if count > 0 || fin then {
          packet.put b pos (if fin then 15 else 14)
          packet.put b pos p.id
          packet.put b pos p.offered
          packet.put b pos count
          for j in 0..count { b[pos + j] = p.tx[(p.offered + j) % WINDOW] }
          pos = pos + count
          p.offered = p.offered + count
          s.sentbytes = s.sentbytes + count
          p.finsent = fin
        }
      }
      if pos > 0 then {
        s.cursor = (i + 1) % 8
        return copy b[0..pos]
      }
    }
  }
  copy ""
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
    for n in maximum p.acked off..off + count { mark p.received n true }
    while p.acked < p.offered && present p.received p.acked {
      mark p.received p.acked false
      p.acked = p.acked + 1
    }
    if kind == 15 then p.finacked = true
  }
  collect s index
}

fn needed s ref State, frame str -> bool = {
  if frame.len == 0 then return false
  let kind = int frame[0]
  if kind != 4 && kind != 5 && kind != 14 && kind != 15 && kind != 16 && kind != 17 && kind != 18 then return true
  var pos = 1
  let id = packet.number frame pos
  if kind == 16 then return id == s.recvlimit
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
  for n in maximum p.acked off..off + count { if !present p.received n then return true }
  false
}
