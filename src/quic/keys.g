-- RFC 9001 sections 6 and 6.6. The packet number determines whether
-- a different phase denotes a reordered old packet or a new phase.
-- Header protection stays fixed throughout the connection.
const PACKET_LIMIT int = 0x800000

const INVALID_LIMIT int = 0x10000000000000

type State = rec
  phase bool,
  read crypto.Keys,
  write crypto.Keys,
  previous crypto.Keys,
  nextread crypto.Keys,
  nextwrite crypto.Keys,
  readsecret arr 32 byte,
  writesecret arr 32 byte,
  retained bool,
  olduntil int,
  largestold int,
  largest int,
  first int,
  sendbase int

fn next s ref State = {
  s.readsecret = crypto.expand s.readsecret "quic ku" "" 32
  s.writesecret = crypto.expand s.writesecret "quic ku" "" 32
  s.nextread = crypto.traffic s.readsecret
  s.nextwrite = crypto.traffic s.writesecret
  s.nextread.hp = s.read.hp
  s.nextwrite.hp = s.write.hp
}

fn install s ref State, readsecret arr 32 byte, writesecret arr 32 byte = {
  s = State { read = crypto.traffic readsecret, write = crypto.traffic writesecret, readsecret = readsecret, writesecret = writesecret, largestold = -1, largest = -1, first = -1 }
  next s
}

fn rotate s ref State, nextsend int = {
  s.previous = s.read
  s.retained = true
  s.olduntil = recovery.NEVER
  s.largestold = s.largest
  s.largest = -1
  s.first = -1
  s.read = s.nextread
  s.write = s.nextwrite
  s.phase = !s.phase
  s.sendbase = nextsend
  next s
}

fn expire s ref State, now int = {
  if s.retained && now >= s.olduntil then {
    s.previous = crypto.Keys { }
    s.retained = false
  }
}

-- Proactively update well before the limit, but only after confirmation
-- of the handshake and an ACK in this phase. Reserve a packet for CLOSE.
fn sendready s ref State, pn int, acknowledged int, confirmed bool, now int -> bool = {
  expire s now
  if pn - s.sendbase >= PACKET_LIMIT / 2 && confirmed && acknowledged >= s.sendbase && s.first >= 0 && !s.retained then rotate s pn
  pn - s.sendbase < PACKET_LIMIT - 1
}

-- Even after expiry attempt a full AEAD authentication with a
-- secret key. A forged phase cannot skip the tag calculation.
fn receive s ref State, phase bool, pn int, header str, body view byte, now int, pto int, nextsend int -> bool = {
  expire s now
  if phase == s.phase then {
    if !crypto.open s.read (u64 pn) header body || pn <= s.largestold then return false
  } else if s.first == -1 && s.retained || s.first >= 0 && pn < s.first then {
    if !s.retained then {
      let discard = crypto.open s.nextread (u64 pn) header body
      return false
    }
    let ok = crypto.open s.previous (u64 pn) header body
    if ok && pn > s.largestold then s.largestold = pn
    return ok
  } else {
    if !crypto.open s.nextread (u64 pn) header body || pn <= s.largest then return false
    rotate s nextsend
  }
  if s.first == -1 && s.retained then s.olduntil = recovery.plus now (recovery.times pto 3)
  if s.first < 0 || pn < s.first then s.first = pn
  if pn > s.largest then s.largest = pn
  true
}
