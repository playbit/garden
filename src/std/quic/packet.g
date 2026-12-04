-- QUIC v1 packet headers, variable-length integers and packet numbers.
-- All offsets and lengths are checked before a slice into a UDP datagram.
type Level = enum#u32 Initial#0 | Early#1 | Handshake#2 | Application#4

fn varsize n int -> int = {
  assert n >= 0 && n < 0x4000000000000000
  if n < 64 then return 1
  if n < 16384 then return 2
  if n < 1073741824 then return 4
  8
}

fn number data str, p ref int -> int = {
  let start = copy p
  if start < 0 || start >= data.len then {
    p = -1
    return -1
  }
  let first = data[start]
  let n = int (u64 1 << u64 (first >> 6))
  if n > data.len - start then {
    p = -1
    return -1
  }
  var v = int (first & 63)
  for i in 1..n { v = 256 * v + int data[start + i] }
  p = start + n
  v
}

fn put data view byte, p ref int, n int = {
  let size = varsize n
  let start = copy p
  assert start >= 0 && start <= data.len - size
  var v = n
  for i in 0..size {
    data[start + size - i - 1] = byte (v % 256)
    v = v / 256
  }
  data[start] = data[start] | (if size == 1 then byte 0 else if size == 2 then byte 64 else if size == 4 then byte 128 else byte 192)
  p = start + size
}

-- RFC 9000 Appendix A.3. expected is largest authenticated + 1 (zero at start).
fn reconstruct expected int, truncated int, width int -> int = {
  if expected < 0 || expected > 0x4000000000000000 || width < 1 || width > 4 then return -1
  let window = int (u64 1 << u64 (8 * width))
  let half = window / 2
  let candidate = int (u64 expected & (0xffffffffffffffff ^ u64 window - 1)) + truncated
  let higher = if candidate <= expected - half then window else 0
  let lower = if candidate > expected + half then window else 0
  let n = candidate + (if candidate < 0x4000000000000000 - window then higher else 0) - (if candidate >= window then lower else 0)
  if n >= 0x4000000000000000 then -1 else n
}

type Header = rec
  level Level,
  dcid int,
  dlen int,
  scid int,
  slen int,
  pn int,
  end int,
  discard bool

-- Short headers use the local endpoint's chosen CID length. A long header
-- ends at its encoded Length, so one UDP datagram can coalesce levels.
-- Server Initial packets have an empty token.
-- Keep the boundary of a discarded long packet so the next coalesced
-- packet can still be processed (RFC 9000 sections 12.2 and 17.2.2).
fn header data str, shortlen int -> opt Header = {
  if data.len < 1 || shortlen < 0 || shortlen > 20 then return None
  if data[0] & 0x80 == 0 then {
    if data[0] & 0x40 == 0 || data.len < 1 + shortlen + 20 then return None
    return Some Header { level = Application, dcid = 1, dlen = shortlen, pn = 1 + shortlen, end = data.len }
  }
  var p = 1
  if tls.take data p 4 != 1 then return None
  let kind = data[0] >> 4 & 3
  if kind > 2 then return None
  var h = Header { level = (if kind == 0 then Initial else if kind == 1 then Early else Handshake) }
  h.dlen = tls.take data p 1
  h.dcid = p
  if p < 0 || h.dlen > data.len - p then return None
  p = p + h.dlen
  h.slen = tls.take data p 1
  h.scid = p
  if p < 0 || h.slen > data.len - p then return None
  p = p + h.slen
  h.discard = data[0] & 0x40 == 0 || h.slen > 20 || h.dlen > 20
  if h.level == Initial then {
    let token = number data p
    if p < 0 || token > data.len - p then return None
    h.discard = h.discard || token != 0
    p = p + token
  }
  let size = number data p
  if p < 0 || size > data.len - p then return None
  h.discard = h.discard || size < 20
  h.pn = p
  h.end = p + size
  Some h
}

type Opened = rec number int, offset int, length int

fn unmask data view byte, h ref Header, key ref crypto.Keys, expected int -> opt Opened = {
  if !crypto.header key data[0..h.end] h.pn true then return None
  let wide = 1 + int (data[0] & 3)
  var truncated = u64 0
  for i in 0..4 { truncated = truncated << 8 | u64 data[h.pn + i] }
  let number = reconstruct expected (int (truncated >> u64 (8 * (4 - wide)))) wide
  let p = h.pn + wide
  Some Opened { number, p, h.end - p - 16 }
}

fn unprotect data view byte, h ref Header, key ref crypto.Keys, expected int -> opt Opened = {
  if let o = unmask data h key expected then {
    if crypto.openpacket key o.number data[0..h.end] h.pn (o.offset - h.pn) then return Some o
  }
  None
}

fn application data view byte, h ref Header, key ref keys.State, expected int, now int, pto int, nextsend int -> opt Opened = {
  if let o = unmask data h key.read expected then {
    let phase = data[0] & 4 != 0
    if keys.receive key phase o.number data[0..h.end] h.pn (o.offset - h.pn) now pto nextsend then return Some o
  }
  None
}

-- Two bytes allow an Initial's PADDING to be included in Length.
-- RFC 9000 section 8.2.2 pads PATH_RESPONSE to the minimum datagram size.
fn seal keys ref crypto.Keys, level Level, phase bool, pn int, dcid str, scid str, token str, frames str, pad bool -> arr byte = {
  assert pn >= 0 && pn < 0x4000000000000000 && dcid.len <= 20 && scid.len <= 20 && frames.len <= 1100
  var b = arr 1200 byte
  var p = 0
  if level == Application then {
    tls.put b p 1 (if phase then 0x47 else 0x43)
    tls.append b p dcid
  } else {
    tls.put b p 1 (if level == Initial then 0xc3 else if level == Early then 0xd3 else 0xe3)
    tls.put b p 4 1
    tls.put b p 1 dcid.len
    tls.append b p dcid
    tls.put b p 1 scid.len
    tls.append b p scid
    if level == Initial then {
      put b p token.len
      tls.append b p token
    }
    let payload = if level == Initial then 1200 - p - 2 else frames.len + 20
    tls.put b p 2 (16384 + payload)
  }
  let start = p
  tls.put b p 4 (pn % 0x100000000)
  let body = p
  assert frames.len <= b.len - body - 16
  tls.append b p frames
  let end = if level == Initial || pad then 1200 else p + 16
  assert crypto.seal keys (u64 pn) b[0..body] b[body..end]
  assert crypto.header keys b[0..end] start false
  copy b[0..end]
}
