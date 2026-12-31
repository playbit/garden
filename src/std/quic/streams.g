-- RFC 9000 sections 2-4 and 19. A connection has room to describe this many
-- streams of its own. Memory and the peer's limit decide how many open.
const LOCAL int = 128

-- The peer may open four, bidirectional or, on HTTP/3, unidirectional.
const PEERS int = 4

const SLOTS int = LOCAL + PEERS

-- Receive bytes stay in pool pages until the caller reads them. Unsent
-- bytes stay in pool pages until next copies them into a recovery frame,
-- which then owns them until its ACK.
-- STREAM type, largest id and offset, two-byte length and half a full Write.
const FRAME_MAX int = 1 + 8 + 8 + 2 + 1024

const CONNECTIONS int = 4

-- The credit a connection starts with. Opening more streams than it can
-- promise INITIAL to raises it, while the pool has room.
const RXDATA int = 1048576

-- Every stream starts with INITIAL, and its window doubles up to WINDOW
-- each time the peer fills it.
const INITIAL int = 16384

const WINDOW int = 262144
const CREDIT int = 16384

-- Limits are page aligned, so a window spans at most one page more than
-- its own size, and the two ends never share a place in rx.
const RXPAGES int = WINDOW / pool.PAGE

-- What a stream takes before it has sent any, at any offset in a page.
const UNSENT int = 8192

const TXPAGES int = UNSENT / pool.PAGE + 1

-- Two pages take any one write from an empty stream. A stream keeps that
-- many reserved and borrows the others.
const TXKEEP int = 2

const STREAMPAGES int = TXKEEP + 1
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
  window int,
  filled bool,
  final int,
  canceled bool,
  peerreset bool,
  stopsent bool,
  rx arr RXPAGES u16,
  tx arr TXPAGES u16,
  txheld int,
  inflight int,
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

-- Kept out of State, which opening and closing a connection copies on the
-- native stack.
global table arr CONNECTIONS arr SLOTS Stream

-- budget is the receive credit the connection's pages can hold. promised is
-- the part of it given out: for every open stream, and every one the peer
-- may still open, its unread window or INITIAL, whichever is more. The rest
-- can go to a stream that needs it, so no stream waits for another's bytes.
type State = rec
  bank int,
  span int,
  locals int,
  reserved int,
  budget int,
  promised int,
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
  clear s
  assert limits s
}

-- Give every page back. Nothing of the connection is left to read.
fn clear s ref State = {
  for i in 0..s.span {
    let p = ref table[s.bank][i]
    if p.used then {
      forget p.rx p.base p.highest
      droptx s p
      p.used = false
    }
  }
  pool.unreserve s.reserved
  s = State { bank = s.bank }
}

-- False when the pool cannot back another connection now.
fn limits s ref State -> bool = {
  assert s.reserved == 0 && s.span == 0
  let need = RXDATA / pool.PAGE + PEERS * STREAMPAGES
  if !pool.reserve need then return false
  s.reserved = need
  s.budget = RXDATA
  s.promised = PEERS * INITIAL
  s.remotemax = PEERS
  s.remotecredit = PEERS
  s.recvlimit = RXDATA
  s.recvcredit = RXDATA
  true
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
  for i in 0..SLOTS {
    if i == s.span || !table[s.bank][i].used then {
      if i == s.span then s.span = i + 1
      table[s.bank][i] = Stream { used = true, attached = id % 2 == 0, id = id, final = (if id % 4 == 2 then 0 else -1), finacked = id % 4 == 3, finsent = id % 4 == 3, fin = id % 4 == 3, rxlimit = INITIAL, window = INITIAL, txlimit = (if id % 4 == 2 then s.unidata else if id % 2 == 0 then s.bidiremote else s.bidilocal) }
      return i
    }
  }
  -1
}

-- Back one more stream of ours. The peer's four were backed at the start.
fn admit s ref State -> bool = {
  if s.locals == LOCAL then return false
  let short = s.promised + INITIAL > s.budget
  let need = STREAMPAGES + (if short then INITIAL / pool.PAGE else 0)
  if !pool.reserve need then return false
  s.reserved = s.reserved + need
  if short then {
    s.budget = s.budget + INITIAL
    s.recvcredit = minimum MAXIMUM (s.recvcredit + INITIAL)
  }
  s.promised = s.promised + INITIAL
  s.locals = s.locals + 1
  true
}

fn open s ref State -> int = {
  if s.localopen >= s.peerstreams || !admit s then return -1
  s.localopen = s.localopen + 1
  allocate s ((s.localopen - 1) * 4)
}

fn openuni s ref State -> int = {
  if s.uniopened >= s.unipeerlimit || !admit s then return -1
  s.uniopened = s.uniopened + 1
  allocate s ((s.uniopened - 1) * 4 + 2)
}

fn accept s ref State -> int = acceptfrom s 1

fn pendingfrom s ref State, kind int -> int = {
  var index = -1
  for i in 0..s.span {
    let p = ref table[s.bank][i]
    if p.used && p.id % 4 == kind && !p.attached && !p.detached then {
      if index < 0 || p.id < table[s.bank][index].id then index = i
    }
  }
  index
}

fn acceptfrom s ref State, kind int -> int = {
  let index = pendingfrom s kind
  if index >= 0 then table[s.bank][index].attached = true
  index
}

fn locate s ref State, id int -> int = {
  for i in 0..s.span { if table[s.bank][i].used && table[s.bank][i].id == id then return i }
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

fn active s ref State, index int -> bool = index >= 0 && index < s.span && table[s.bank][index].used && table[s.bank][index].attached

-- The first missing byte in start..end, or end.
fn contiguous rx ref arr RXPAGES u16, start int, end int -> int = {
  var pos = start
  while pos < end {
    let page = rx[pos / pool.PAGE % RXPAGES]
    if page == 0 then return pos
    let seen = ref pool.pages[int page - 1].seen
    let stop = minimum end ((pos / pool.PAGE + 1) * pool.PAGE)
    while pos < stop {
      let n = pos % pool.PAGE
      if n % 8 == 0 && seen[n / 8] == 255 then pos = pos + 8 else if seen[n / 8] & byte 1 << byte (n % 8) != 0 then pos = pos + 1 else return pos
    }
  }
  end
}

fn fetch rx ref arr RXPAGES u16, start int, end int -> arr byte = {
  assert start <= end && end - start <= 2048
  var b = arr 2048 byte
  var pos = start
  while pos < end {
    let n = pos % pool.PAGE
    let count = minimum (end - pos) (pool.PAGE - n)
    blit b[pos - start..pos - start + count] pool.pages[int rx[pos / pool.PAGE % RXPAGES] - 1].bytes[n..n + count]
    pos = pos + count
  }
  copy b[0..end - start]
}

-- Free the pages that hold any of start..end.
fn forget rx ref arr RXPAGES u16, start int, end int = {
  if start >= end then return
  for i in start / pool.PAGE..(end - 1) / pool.PAGE + 1 {
    let place = i % RXPAGES
    if rx[place] != 0 then {
      pool.give rx[place]
      rx[place] = 0
    }
  }
}

fn droptx s ref State, p ref Stream = { for i in 0..TXPAGES { if p.tx[i] != 0 then freetx s p i } }

fn freetx s ref State, p ref Stream, place int = {
  pool.give p.tx[place]
  p.tx[place] = 0
  if p.txheld > TXKEEP then {
    pool.unreserve 1
    s.reserved = s.reserved - 1
  }
  p.txheld = p.txheld - 1
}

fn interrupt s ref State, p ref Stream = {
  p.resetting = true
  droptx s p
}

fn senddone p ref Stream -> bool = p.resetacked || p.finacked && p.inflight == 0

fn collect s ref State, index int = {
  let p = ref table[s.bank][index]
  if p.detached && senddone p && p.final >= 0 && p.base == p.final then {
    if p.id % 4 == 1 then s.remotecredit = minimum MAXSTREAMS (s.remotecredit + 1)
    if p.id % 4 == 3 then s.unicredit = minimum MAXSTREAMS (s.unicredit + 1)
    droptx s p
    p.used = false
    if p.id % 2 == 0 then {
      s.promised = s.promised - INITIAL
      s.locals = s.locals - 1
      s.reserved = s.reserved - STREAMPAGES
      pool.unreserve STREAMPAGES
    }
    while s.span > 0 && !table[s.bank][s.span - 1].used { s.span = s.span - 1 }
  }
}

fn sendstatus s ref State, index int -> Status = {
  if !active s index then return Invalid
  let p = ref table[s.bank][index]
  if p.id % 4 == 3 then return Invalid
  if p.resetting then return StreamReset
  if p.fin then return Eof
  Ok
}

fn write s ref State, index int, data str -> Status = {
  if data.len == 0 || data.len > 2048 then return Invalid
  let state = sendstatus s index
  if state != Ok then return state
  let p = ref table[s.bank][index]
  if data.len > MAXIMUM - p.written then return Again
  let end = p.written + data.len
  if end - p.offered > UNSENT then return Again
  let first = p.written / pool.PAGE
  let last = (end - 1) / pool.PAGE
  for i in first..last + 1 {
    if p.tx[i % TXPAGES] != 0 then continue
    if p.txheld >= TXKEEP then {
      if !pool.reserve 1 then return Again
      s.reserved = s.reserved + 1
    }
    p.tx[i % TXPAGES] = pool.take ()
    p.txheld = p.txheld + 1
  }
  var pos = 0
  while pos < data.len {
    let n = (p.written + pos) % pool.PAGE
    let count = minimum (data.len - pos) (pool.PAGE - n)
    blit pool.pages[int p.tx[(p.written + pos) / pool.PAGE % TXPAGES] - 1].bytes[n..n + count] data[pos..pos + count]
    pos = pos + count
  }
  p.written = end
  Ok
}

-- Move count unsent bytes to a frame and free the pages they leave.
fn unload s ref State, p ref Stream, out view byte = {
  var pos = 0
  while pos < out.len {
    let place = p.offered / pool.PAGE % TXPAGES
    let n = p.offered % pool.PAGE
    let count = minimum (out.len - pos) (pool.PAGE - n)
    blit out[pos..pos + count] pool.pages[int p.tx[place] - 1].bytes[n..n + count]
    pos = pos + count
    p.offered = p.offered + count
    if p.offered % pool.PAGE == 0 || p.offered == p.written then freetx s p place
  }
}

fn finish s ref State, index int -> Status = {
  if !active s index then return Invalid
  let p = ref table[s.bank][index]
  if p.id % 4 == 3 then return Invalid
  if p.resetting then return StreamReset
  p.fin = true
  Ok
}

-- Consumed bytes return connection credit, including bytes discarded
-- after local cancellation and unused gaps covered by RESET's final size.
-- A stream with nothing unread holds no page.
fn consume s ref State, p ref Stream, end int = {
  let count = end - p.base
  assert count >= 0
  let before = share p
  if p.highest > p.rxlimit - 1024 then p.filled = true
  forget p.rx p.base (if end == p.highest then end else end / pool.PAGE * pool.PAGE)
  s.recvcredit = minimum MAXIMUM (s.recvcredit + count)
  p.base = end
  s.promised = s.promised + share p - before
}

-- What a stream may still cost its connection.
fn share p ref Stream -> int = maximum INITIAL (p.rxlimit - p.base)

fn read s ref State, index int -> Result = {
  if !active s index then return Result { status = Invalid }
  let p = ref table[s.bank][index]
  if p.id % 4 == 2 then return Result { status = Invalid }
  if p.canceled || p.peerreset then return Result { status = StreamReset }
  let end = contiguous p.rx p.base (minimum p.highest (p.base + 2048))
  if end > p.base then {
    let bytes = fetch p.rx p.base end
    consume s p end
    return Result { Ok, bytes }
  }
  Result { status = (if p.final == p.base then Eof else Again) }
}

-- What a reader can still take after its connection is gone. The pages stay
-- where they are, reserved by the tail in place of the connection.
type Tail = rec
  rx arr RXPAGES u16,
  base int,
  end int,
  last Status

fn detach s ref State, index int -> Tail = {
  let p = ref table[s.bank][index]
  if p.canceled || p.peerreset || p.id % 4 == 2 then return Tail { last = (if p.id % 4 == 2 then Invalid else StreamReset) }
  let end = contiguous p.rx p.base p.highest
  forget p.rx (if end == p.base then end else ((end - 1) / pool.PAGE + 1) * pool.PAGE) p.highest
  let tail = Tail { rx = p.rx, base = p.base, end = end, last = (if p.final == end then Eof else Lost) }
  for page in tail.rx { if page != 0 then s.reserved = s.reserved - 1 }
  p.rx = arr RXPAGES u16
  consume s p p.highest
  tail
}

fn readtail t ref Tail -> Result = {
  if t.base == t.end then return Result { status = t.last }
  let end = minimum t.end (t.base + 2048)
  let bytes = fetch t.rx t.base end
  droptail t end
  Result { Ok, bytes }
}

-- Free the tail up to end and return its reservation.
fn droptail t ref Tail, end int = {
  let before = pool.held
  forget t.rx t.base (if end == t.end then end else end / pool.PAGE * pool.PAGE)
  pool.unreserve (before - pool.held)
  t.base = end
}

fn abandon s ref State, index int = {
  let p = ref table[s.bank][index]
  p.canceled = true
  if !senddone p then interrupt s p
  consume s p p.highest
}

fn reset s ref State, index int -> Status = {
  if !active s index then return Invalid
  abandon s index
  Ok
}

fn release s ref State, index int = {
  if !active s index then return
  let p = ref table[s.bank][index]
  p.attached = false
  p.detached = true
  p.canceled = true
  if !p.finsent && !senddone p then interrupt s p
  consume s p p.highest
  collect s index
}

-- Take STREAM data, or a RESET's final size. A reset after every byte up
-- to the final size is consumed has nothing left to interrupt, so it is
-- ignored: RFC 9000 section 3.2, "Data Read".
-- Bytes at or past highest are new. Only earlier ones can disagree.
fn incoming s ref State, index int, offset int, data str, fin bool, reset bool -> int = {
  if offset < 0 || data.len > MAXIMUM - offset then return errors.FRAME_ENCODING
  let end = offset + data.len
  let p = ref table[s.bank][index]
  if p.final >= 0 && (end > p.final || fin && end != p.final) || fin && end < p.highest then return errors.FINAL_SIZE
  if end > p.rxlimit then return errors.FLOW_CONTROL
  let growth = maximum 0 (end - p.highest)
  if growth > s.recvlimit - s.recvbytes then return errors.FLOW_CONTROL
  if reset && p.final == p.base then return 0
  let start = offset + minimum data.len (maximum 0 (p.base - offset))
  let keep = !reset && !p.canceled && !p.peerreset
  if keep && start < p.highest && !agrees p.rx start data[start - offset..data.len] then return errors.PROTOCOL_VIOLATION
  s.recvbytes = s.recvbytes + growth
  p.highest = p.highest + growth
  if fin then {
    let before = share p
    p.final = end
    p.rxlimit = (end + pool.PAGE - 1) / pool.PAGE * pool.PAGE
    s.promised = s.promised + share p - before
  }
  if reset then p.peerreset = true
  if !keep || reset then {
    consume s p p.highest
    collect s index
    return 0
  }
  insert p.rx start data[start - offset..data.len]
  0
}

fn agrees rx ref arr RXPAGES u16, start int, data str -> bool = {
  for i in 0..data.len {
    let pos = start + i
    let page = rx[pos / pool.PAGE % RXPAGES]
    let n = pos % pool.PAGE
    if page != 0 && pool.pages[int page - 1].seen[n / 8] & byte 1 << byte (n % 8) != 0 && pool.pages[int page - 1].bytes[n] != data[i] then return false
  }
  true
}

fn insert rx ref arr RXPAGES u16, start int, data str = {
  var done = 0
  while done < data.len {
    let pos = start + done
    let place = pos / pool.PAGE % RXPAGES
    if rx[place] == 0 then rx[place] = pool.take ()
    let page = ref pool.pages[int rx[place] - 1]
    var n = pos % pool.PAGE
    let stop = minimum pool.PAGE (n + data.len - done)
    blit page.bytes[n..stop] data[done..done + stop - n]
    done = done + stop - n
    while n < stop {
      if n % 8 == 0 && stop - n >= 8 then {
        page.seen[n / 8] = 255
        n = n + 8
      } else {
        page.seen[n / 8] = page.seen[n / 8] | byte 1 << byte (n % 8)
        n = n + 1
      }
    }
  }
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
  let p = ref table[s.bank][index]
  if kind == 5 && !p.resetting && !senddone p then {
    interrupt s p
    p.error = value
  }
  if kind == 17 then p.txlimit = maximum p.txlimit value
  0
}

-- The limit this stream should have now, or its present one while the change
-- is not worth a frame. A peer that filled the window gets twice as much.
-- A stream takes at most half of the unpromised budget past INITIAL, so
-- streams which stop reading leave the others a share.
fn extended s ref State, p ref Stream -> int = {
  if p.canceled || p.final >= 0 then return p.rxlimit
  let floor = p.base / pool.PAGE * pool.PAGE
  let want = if p.filled then minimum WINDOW (2 * p.window) else p.window
  if floor + want == p.rxlimit then return p.rxlimit
  let most = (p.base + share p + (s.budget - s.promised) / 2) / pool.PAGE * pool.PAGE
  let limit = maximum (floor + INITIAL) (minimum (floor + want) most)
  if limit > MAXIMUM || limit - p.rxlimit < minimum CREDIT ((limit - floor) / 4) then p.rxlimit else limit
}

fn extend s ref State, p ref Stream, limit int = {
  let before = share p
  p.rxlimit = limit
  p.window = limit - p.base / pool.PAGE * pool.PAGE
  p.filled = false
  s.promised = s.promised + share p - before
  assert s.promised <= s.budget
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
  if credit >= CREDIT || credit > 0 && s.recvlimit - s.recvbytes <= WINDOW then {
    s.recvlimit = s.recvcredit
    packet.put b pos 16
    packet.put b pos s.recvlimit
    return copy b[0..pos]
  }
  for step in 0..s.span {
    let i = (s.cursor + step) % s.span
    let p = ref table[s.bank][i]
    if p.used then {
      let limit = extended s p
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
      } else if limit > p.rxlimit then {
        extend s p limit
        packet.put b pos 17
        packet.put b pos p.id
        packet.put b pos p.rxlimit
      } else if !p.resetting && !p.finsent then {
        let count = minimum 1024 (minimum (p.written - p.offered) (minimum (p.txlimit - p.offered) (s.sendlimit - s.sentbytes)))
        let fin = p.fin && p.offered + count == p.written
        if count > 0 || fin then {
          packet.put b pos (if fin then 15 else 14)
          packet.put b pos p.id
          packet.put b pos p.offered
          packet.put b pos count
          unload s p b[pos..pos + count]
          pos = pos + count
          p.inflight = p.inflight + 1
          s.sentbytes = s.sentbytes + count
          p.finsent = fin
        }
      }
      if pos > 0 then {
        s.cursor = i + 1
        return copy b[0..pos]
      }
    }
  }
  copy ""
}

-- The packet engine reports each frame it sent once.
fn acknowledge s ref State, frame str = {
  if frame.len == 0 then return
  let kind = int frame[0]
  if kind != 14 && kind != 15 && kind != 4 then return
  var pos = 1
  let index = locate s (packet.number frame pos)
  if index < 0 then return
  let p = ref table[s.bank][index]
  if kind == 4 then p.resetacked = true else {
    p.inflight = p.inflight - 1
    assert p.inflight >= 0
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
  let p = ref table[s.bank][index]
  if kind == 4 then return !senddone p
  if kind == 5 then return p.final < 0 && !p.peerreset
  if kind == 17 then return p.final < 0 && !p.canceled && packet.number frame pos == p.rxlimit
  !p.resetting && !senddone p
}
