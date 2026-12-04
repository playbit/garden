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
  keyerror bool,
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

-- Select protection material from fixed addresses before checking the
-- tag. The opposite phase uses old keys for an earlier number and next
-- keys otherwise. After old keys expire, the latter serve as dummy keys.
fn receive s ref State, phase bool, pn int, data view byte, offset int, width int, now int, pto int, nextsend int -> bool = {
  expire s now
  let current = if phase == s.phase then byte 255 else byte 0
  let before = if pn < s.first then byte 255 else byte 0
  let waiting = if s.first < 0 && s.retained then byte 255 else byte 0
  let old = (before | waiting) & (current ^ 255)
  let prior = old & (if s.retained then byte 255 else byte 0)
  let future = (prior | current) ^ 255
  var key = crypto.Keys { }
  for i in 0..key.cipher.len {
    key.cipher[i] = s.read.cipher[i] & current | s.previous.cipher[i] & prior | s.nextread.cipher[i] & future
  }
  for i in 0..key.iv.len {
    key.iv[i] = s.read.iv[i] & current | s.previous.iv[i] & prior | s.nextread.iv[i] & future
  }
  if !crypto.openpacket key pn data offset width then return false
  if current != 0 then {
    if pn <= s.largestold then {
      s.keyerror = true
      return false
    }
  } else if old != 0 then {
    if !s.retained then return false
    if pn > s.largestold then s.largestold = pn
    return true
  } else {
    if pn <= s.largest then {
      s.keyerror = true
      return false
    }
    rotate s nextsend
  }
  if s.first == -1 && s.retained then s.olduntil = recovery.plus now (recovery.times pto 3)
  if s.first < 0 || pn < s.first then s.first = pn
  if pn > s.largest then s.largest = pn
  true
}
