-- RFC 9002 sections 5-7. One client path, three packet number spaces.
-- Times are monotonic nanoseconds. The packet writer numbers each space
-- consecutively and retains frame ownership for each in-flight number.
type Range = rec lo int, hi int

type Sample = rec next int, time int

type Space = rec
  next int,
  largest int,
  lastsend int,
  eliciting int,
  deadline int,
  retired bool,
  firstlost int,
  lastlost int,
  loststart int,
  pure arr 128 Sample

type Sent = rec
  space int,
  pn int,
  time int,
  bytes int,
  eliciting bool

type State = rec
  spaces arr 3 Space,
  packets arr 128 Sent,
  npackets int,
  mss int,
  flight int,
  window int,
  threshold int,
  credit int,
  recovery int,
  latest int,
  minimum int,
  smoothed int,
  variance int,
  firstsample int,
  maxdelay int,
  backoff int,
  activity int,
  pacetime int,
  debt int,
  validated bool,
  confirmed bool,
  handshakekeys bool

type Events = rec acked buffer 128 int, lost buffer 128 int, probe bool
type Alarm = rec time int, space int, loss bool

const NEVER int = 0x7fffffffffffffff
const GRANULARITY int = 1000000

-- RFC 9002 section 7.7. Budget one congestion window per smoothed
-- RTT at full datagram size. A short packet still costs one token.
-- Before the first sample keep the initial ten packets per timer tick.
fn spacing s ref State -> int = {
  if s.firstsample < 0 then return GRANULARITY / 10
  larger 1 (s.smoothed / (s.window / s.mss))
}

-- Whole tokens owed as of pacetime. Keep the partial interval while
-- draining debt. An idle sender cannot save more than ten packets.
fn sendat s ref State -> int = if s.debt < 10 then 0 else plus s.pacetime (spacing s)

fn charge s ref State, now int = {
  let interval = spacing s
  let paid = (now - s.pacetime) / interval
  if paid >= s.debt then {
    s.pacetime = now
    s.debt = 1
  } else {
    s.pacetime = s.pacetime + paid * interval
    s.debt = smaller 10 (s.debt - paid + 1)
  }
}

fn smaller a int, b int -> int = if a < b then a else b
fn larger a int, b int -> int = if a > b then a else b
fn plus a int, b int -> int = if a > NEVER - b then NEVER else a + b
fn times a int, b int -> int = if a > NEVER / b then NEVER else a * b

-- RFC 9000 section 19.3. Decode the ACK delay supplied by the peer.
-- Saturate before multiplication; an unreasonable delay cannot overflow.
fn delayns encoded int, exponent int -> int = {
  assert encoded >= 0 && exponent >= 0 && exponent <= 20
  times encoded (1000 * int (u64 1 << u64 exponent))
}

fn init s ref State, mss int = {
  assert mss >= 1200 && mss <= 65527
  s = State { mss = mss, window = smaller (10 * mss) (larger 14720 (2 * mss)), threshold = NEVER, recovery = -1, smoothed = 333000000, variance = 166500000, firstsample = -1, maxdelay = 25000000, activity = -1 }
  for i in 0..3 {
    s.spaces[i].largest = -1
    s.spaces[i].deadline = -1
    s.spaces[i].firstlost = -1
    s.spaces[i].lastlost = -1
  }
}

-- Normal sends leave 32 sent records for PTO probes, which bypass the
-- congestion window. Pure ACKs need neither a slot nor window credit.
fn cansend s ref State, bytes int -> bool = {
  if bytes == 0 then return true
  bytes > 0 && bytes <= s.mss && s.npackets < 96 && bytes <= s.window - s.flight
}

-- Call after writing the packet to UDP. bytes is the on-wire QUIC size
-- for packets containing PADDING or ack-eliciting frames, zero otherwise.
fn sent s ref State, space int, pn int, now int, bytes int, eliciting bool -> bool = {
  if space < 0 || space >= 3 || now < 0 || pn < 0 || pn >= 0x4000000000000000 || bytes < 0 || bytes > s.mss then return false
  let q = ref s.spaces[space]
  if q.retired || pn != q.next || now < s.activity || bytes == 0 && eliciting || bytes > 0 && s.npackets == 128 then return false
  s.activity = now
  q.next = pn + 1
  if bytes == 0 then {
    q.pure[pn % 128] = Sample { pn + 1, now }
    return true
  }
  charge s now
  s.packets[s.npackets] = Sent { space, pn, now, bytes, eliciting }
  s.npackets = s.npackets + 1
  s.flight = s.flight + bytes
  if eliciting then {
    q.eliciting = q.eliciting + 1
    q.lastsend = now
  }
  true
}

-- Ignoring ACK delay before confirmation is permitted by section 5.3.
fn sample s ref State, rtt int, delay int, now int = {
  s.latest = rtt
  if s.firstsample < 0 then {
    s.firstsample = now
    s.minimum = rtt
    s.smoothed = rtt
    s.variance = rtt / 2
    return
  }
  s.minimum = smaller s.minimum rtt
  let d = if s.confirmed then smaller delay s.maxdelay else 0
  let adjusted = if d <= rtt - s.minimum then rtt - d else rtt
  let delta = adjusted - s.smoothed
  let error = if delta < 0 then -delta else delta
  s.variance = s.variance + (error - s.variance) / 4
  s.smoothed = s.smoothed + delta / 8
}

fn pto s ref State, app bool -> int = {
  let base = plus s.smoothed (larger GRANULARITY (times s.variance 4))
  if app then plus base s.maxdelay else base
}

fn included ranges slice Range, pn int -> bool = {
  for r in ranges {
    if pn > r.hi then return false
    if pn >= r.lo then return true
  }
  false
}

-- Compact in place in send order. A persistent loss run must consist of
-- consecutive packet numbers after the first RTT sample. An intervening
-- ACK or an untracked ACK-only packet splits the run. RFC 9002 section
-- 7.6.2 permits evaluating persistent congestion in one number space.
fn losses s ref State, space int, now int, e ref Events -> bool = {
  let q = ref s.spaces[space]
  let rtt = larger s.smoothed s.latest
  let limit = larger GRANULARITY (plus rtt (rtt / 8))
  let persistent = times (pto s true) 3
  q.deadline = -1
  var newest = -1
  var collapse = false
  var keep = 0
  for i in 0..s.npackets {
    let p = s.packets[i]
    var lost = false
    if p.space == space && p.pn <= q.largest then {
      let due = plus p.time limit
      lost = q.largest - p.pn >= 3 || due <= now
      if !lost && (q.deadline < 0 || due < q.deadline) then q.deadline = due
    }
    if lost then {
      push e.lost p.pn
      s.flight = s.flight - p.bytes
      newest = p.time
      if p.eliciting then q.eliciting = q.eliciting - 1
      if s.firstsample >= 0 && p.time > s.firstsample then {
        if p.pn != q.lastlost + 1 then q.firstlost = -1
        if p.eliciting then {
          if q.firstlost < 0 then {
            q.firstlost = p.pn
            q.loststart = p.time
          } else if p.time - q.loststart > persistent then collapse = true
        }
        q.lastlost = p.pn
      }
    } else {
      s.packets[keep] = p
      keep = keep + 1
    }
  }
  s.npackets = keep
  if newest > s.recovery then {
    s.threshold = larger (2 * s.mss) (s.window / 2)
    s.window = s.threshold
    s.recovery = now
    s.credit = 0
  }
  if collapse then {
    s.window = 2 * s.mss
    s.recovery = -1
    s.credit = 0
    q.firstlost = -1
  }
  collapse
}

-- Ranges are descending and inclusive. Validate the complete frame
-- before changing state. No loop takes a peer packet number as a bound.
-- A delayed ACK can acknowledge a packet already declared lost.
fn ack s ref State, space int, ranges slice Range, delay int, now int, e ref Events -> bool = {
  e = Events { }
  if space < 0 || space >= 3 || ranges.len == 0 || delay < 0 || now < 0 || now < s.activity then return false
  let q = ref s.spaces[space]
  if q.retired || ranges[0].hi >= q.next then return false
  for i in 0..ranges.len {
    let r = ranges[i]
    if r.lo < 0 || r.hi < r.lo then return false
    if i > 0 && r.hi >= ranges[i - 1].lo - 1 then return false
  }
  s.activity = now
  let largest = ranges[0].hi
  q.largest = larger q.largest largest
  if space == 1 then s.validated = true
  if q.firstlost >= 0 then {
    for r in ranges { if r.lo <= q.lastlost && r.hi >= q.firstlost then q.firstlost = -1 }
  }
  let limited = s.flight + s.mss > s.window
  var sampled = -1
  for i in 0..128 {
    let pure = q.pure[i]
    if pure.next > 0 && included ranges (pure.next - 1) then {
      if pure.next == largest + 1 then sampled = pure.time
      q.pure[i].next = 0
    }
  }
  var eliciting = false
  var newbytes = 0
  var keep = 0
  for i in 0..s.npackets {
    let p = s.packets[i]
    if p.space == space && included ranges p.pn then {
      push e.acked p.pn
      s.flight = s.flight - p.bytes
      if p.time > s.recovery then newbytes = newbytes + p.bytes
      if p.eliciting then {
        q.eliciting = q.eliciting - 1
        eliciting = true
      }
      if p.pn == largest then sampled = p.time
    } else {
      s.packets[keep] = p
      keep = keep + 1
    }
  }
  s.npackets = keep
  if !eliciting && sampled < 0 && e.acked.len == 0 then return true
  if sampled >= 0 && eliciting then sample s (now - sampled) (if space == 2 then delay else 0) now
  let prior = s.recovery
  let collapsed = losses s space now e
  if !collapsed && prior == s.recovery && limited then {
    if s.window < s.threshold then s.window = s.window + newbytes else {
      s.credit = s.credit + newbytes
      if s.credit >= s.window then {
        s.credit = s.credit - s.window
        s.window = s.window + s.mss
      }
    }
  }
  if s.confirmed || s.validated then s.backoff = 0
  true
}

-- A loss deadline always takes priority over PTO. The anti-deadlock
-- deadline remains anchored when a caller polls without new input.
-- RFC 9002 section 6.2.1 forbids application PTO before confirmation.
-- Its in-flight packets must not suppress the address-validation timer.
fn timer s ref State, now int -> Alarm = {
  assert now >= 0
  if s.activity < 0 then s.activity = now
  var alarm = Alarm { time = -1 }
  for i in 0..3 {
    let due = s.spaces[i].deadline
    if due >= 0 && (alarm.time < 0 || due < alarm.time) then alarm = Alarm { due, i, true }
  }
  if alarm.loss then return alarm
  var count = 0
  for i in 0..3 {
    let q = ref s.spaces[i]
    if q.eliciting > 0 && (i < 2 || s.confirmed) then {
      count = count + q.eliciting
      let due = plus q.lastsend (times (pto s (i == 2)) (int (u64 1 << u64 s.backoff)))
      if alarm.time < 0 || due < alarm.time then alarm = Alarm { due, i, false }
    }
  }
  if count == 0 && !s.confirmed && !s.validated then {
    let level = if s.handshakekeys then 1 else 0
    let delay = times (pto s false) (int (u64 1 << u64 s.backoff))
    alarm = Alarm { plus s.activity delay, level, false }
  }
  if alarm.time >= 0 && !s.confirmed && !s.validated && s.handshakekeys then alarm.space = 1
  alarm
}

-- One probe suffices. Do not declare packets lost or reduce cwnd.
fn expire s ref State, alarm Alarm, now int, e ref Events = {
  e = Events { }
  let current = timer s now
  if current.time < 0 || current.time != alarm.time || alarm.space != current.space || alarm.loss != current.loss || now < current.time then return
  s.activity = now
  if alarm.loss then {
    let _ = losses s alarm.space now e
  } else {
    s.backoff = smaller (s.backoff + 1) 62
    e.probe = true
  }
}

-- RFC 9002 section 6.4 also discards outstanding 0-RTT recovery state.
-- Its application packet number space remains open for 1-RTT (section 4.1).
fn discard s ref State, space int = {
  assert space >= 0 && space < 3
  let q = ref s.spaces[space]
  q.retired = space != 2
  q.deadline = -1
  q.eliciting = 0
  var keep = 0
  for i in 0..s.npackets {
    let p = s.packets[i]
    if p.space == space then s.flight = s.flight - p.bytes else {
      s.packets[keep] = p
      keep = keep + 1
    }
  }
  s.npackets = keep
  s.backoff = 0
}
