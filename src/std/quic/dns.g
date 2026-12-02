-- RFC 1035 sections 4.1 and 4.2. One recursive A query, sent to the
-- lease's resolver. The caller authenticates the original TLS name.
fn question name str, id arr 2 byte -> buffer 272 byte = {
  var msg = buffer 272 byte
  if !x509.dnsname name then return msg
  var h = arr 12 byte
  store h 0 id
  h[2] = 1
  h[5] = 1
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

fn answer msg str, query str -> opt arr 4 byte = {
  if query.len < 18 || msg.len < query.len || msg[0] != query[0] || msg[1] != query[1] || msg[2] & 250 != 128 || msg[3] & 15 != 0 || word msg 4 != 1 then return None
  var p = 12
  if let echoed = name msg p then {
    if !x509.equal echoed query[12..query.len - 4] || p + 4 > msg.len || word msg p != 1 || word msg (p + 2) != 1 then return None
    var owner = echoed
    p = p + 4
    for _ in 0..word msg 6 {
      if let actual = name msg p then {
        if p + 10 > msg.len then return None
        let kind = word msg p
        let class = word msg (p + 2)
        let size = word msg (p + 8)
        p = p + 10
        if size > msg.len - p then return None
        if class == 1 && x509.equal owner actual then {
          if kind == 1 && size == 4 then {
            var ip = arr 4 byte
            for i in 0..4 { ip[i] = msg[p + i] }
            return Some ip
          }
          if kind == 5 then {
            var end = p
            if let alias = name msg end then {
              if end != p + size then return None
              owner = alias
            } else return None
          }
        }
        p = p + size
      } else return None
    }
  }
  None
}
