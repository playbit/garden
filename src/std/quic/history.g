-- A bounded receive history per packet number space. When it fills, packets
-- below the oldest retained range are discarded (RFC 9000 section 13.2.3).
type State = rec
  groups arr 32 recovery.Range,
  count int,
  floor int,
  largestreceived int,
  pending bool

fn expected h ref State -> int = if h.count == 0 then 0 else h.groups[0].hi + 1

-- Returns true once per authenticated packet, including pure ACKs.
fn record h ref State, pn int, now int -> bool = {
  if pn < h.floor then return false
  if pn >= expected h then h.largestreceived = now
  var pos = 0
  while pos < h.count && pn < h.groups[pos].lo { pos = pos + 1 }
  if pos < h.count && pn <= h.groups[pos].hi then return false
  if pos > 0 && h.groups[pos - 1].lo == pn + 1 then {
    h.groups[pos - 1].lo = pn
    if pos < h.count && h.groups[pos].hi == pn - 1 then {
      h.groups[pos - 1].lo = h.groups[pos].lo
      for i in pos..h.count - 1 { h.groups[i] = h.groups[i + 1] }
      h.count = h.count - 1
    }
    return true
  }
  if pos < h.count && h.groups[pos].hi == pn - 1 then {
    h.groups[pos].hi = pn
    return true
  }
  if h.count == 32 then {
    if pos == 32 then return false
    h.floor = h.groups[31].hi + 1
    h.count = 31
  }
  h.count = h.count + 1
  var i = h.count - 1
  while i > pos {
    h.groups[i] = h.groups[i - 1]
    i = i - 1
  }
  h.groups[pos] = recovery.Range { pn, pn }
  true
}

-- RFC 9000 sections 13.2.5 and 19.3. We advertise the default exponent 3.
fn encode h ref State, count int, now int -> arr byte = {
  assert count > 0 && count <= h.count
  var out = arr 544 byte
  var p = 0
  packet.put out p 2
  packet.put out p h.groups[0].hi
  packet.put out p ((now - h.largestreceived) / 8000)
  packet.put out p (count - 1)
  packet.put out p (h.groups[0].hi - h.groups[0].lo)
  for i in 1..count {
    packet.put out p (h.groups[i - 1].lo - h.groups[i].hi - 2)
    packet.put out p (h.groups[i].hi - h.groups[i].lo)
  }
  copy out[0..p]
}

-- The wire count is bounded by the remaining datagram bytes. A peer may
-- describe more than 32 disjoint ACK ranges even when we have few in flight.
fn ranges body str, cursor ref int, out ref buffer 728 recovery.Range -> int = {
  var p = copy cursor
  let hi = packet.number body p
  let delay = packet.number body p
  let n = packet.number body p
  let first = packet.number body p
  if p < 0 || first > hi || n >= 728 || n > (body.len - p) / 2 then return -1
  var lo = hi - first
  push out recovery.Range { lo, hi }
  for _ in 0..n {
    let gap = packet.number body p
    let length = packet.number body p
    if p < 0 || gap > lo - 2 then return -1
    let end = lo - gap - 2
    if length > end then return -1
    lo = end - length
    push out recovery.Range { lo, end }
  }
  cursor = p
  delay
}
