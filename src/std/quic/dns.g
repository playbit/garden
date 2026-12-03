-- RFC 6891 section 6. An EDNS(0) OPT with 1232 bytes of UDP payload fits
-- a 1280-byte path even with IPv6 and UDP headers.
const UDP_MAX int = 1232

const OPT_SIZE int = 11
const QUERY_MAX int = 12 + 255 + 4 + OPT_SIZE

-- RFC 1035 sections 4.1 and 4.2. One recursive A query, sent to the
-- lease's resolver. The caller authenticates the original TLS name.
fn question name str, id arr 2 byte -> buffer QUERY_MAX byte = {
  var msg = buffer QUERY_MAX byte
  if !x509.dnsname name then return msg
  var h = arr 12 byte
  store h 0 id
  h[2] = 1
  h[5] = 1
  h[11] = 1
  for b in h { push msg b }
  var start = 0
  for i in 0..name.len + 1 {
    if i == name.len || name[i] == 46 then {
      push msg (byte (i - start))
      for b in name[start..i] { push msg (x509.lower b) }
      start = i + 1
    }
  }
  push msg 0
  push msg 0
  push msg 1
  push msg 0
  push msg 1
  var opt = arr OPT_SIZE byte
  opt[2] = 41
  opt[3] = byte (UDP_MAX / 256)
  opt[4] = byte (UDP_MAX % 256)
  for b in opt { push msg b }
  msg
}

fn word msg str, offset int -> int = 256 * int msg[offset] + int msg[offset + 1]

-- A compressed name may only refer to an earlier occurrence. Bound both
-- pointer traversals and the expanded name; advance the caller by its wire size.
fn name msg str, pos ref int -> opt buffer 255 byte = {
  var out = buffer 255 byte
  var p = copy pos
  var jump = false
  for _ in 0..256 {
    if p >= msg.len then return None
    let n = int msg[p]
    if n >= 192 then {
      if p + 2 > msg.len then return None
      let dest = (n - 192) * 256 + int msg[p + 1]
      if dest < 12 || dest >= p then return None
      if !jump then pos = p + 2
      jump = true
      p = dest
    } else {
      if n > 63 || n > msg.len - p - 1 || out.len + n + 1 > 255 then return None
      push out (byte n)
      p = p + 1
      for b in msg[p..p + n] { push out (x509.lower b) }
      p = p + n
      if !jump then pos = p
      if n == 0 then return Some out
    }
  }
  None
}

type Answer = enum#byte Ignore#0 | Truncated#1 | Resolved#2

fn answer msg str, query str, ip ref arr 4 byte -> Answer = {
  if query.len < 18 + OPT_SIZE || msg.len < 12 || msg.len > UDP_MAX || msg[0] != query[0] || msg[1] != query[1] || msg[2] & 0xf8 != 0x80 || word msg 4 != 1 then return Ignore
  var p = 12
  if let echoed = name msg p then {
    if !x509.equal echoed query[12..query.len - OPT_SIZE - 4] || p + 4 > msg.len || word msg p != 1 || word msg (p + 2) != 1 then return Ignore
    if msg[2] & 2 != 0 then return Truncated
    if msg[3] & 15 != 0 then return Ignore
    var owner = echoed
    p = p + 4
    for _ in 0..word msg 6 {
      if let actual = name msg p then {
        if p + 10 > msg.len then return Ignore
        let kind = word msg p
        let class = word msg (p + 2)
        let size = word msg (p + 8)
        p = p + 10
        if size > msg.len - p then return Ignore
        if class == 1 && x509.equal owner actual then {
          if kind == 1 && size == 4 then {
            for i in 0..4 { ip[i] = msg[p + i] }
            return Resolved
          }
          if kind == 5 then {
            var end = p
            if let alias = name msg end then {
              if end != p + size then return Ignore
              owner = alias
            } else return Ignore
          }
        }
        p = p + size
      } else return Ignore
    }
  }
  Ignore
}
