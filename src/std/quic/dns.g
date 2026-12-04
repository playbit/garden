-- RFC 6891 section 6. An EDNS(0) OPT with 1232 bytes of UDP payload fits
-- a 1280-byte path even with IPv6 and UDP headers.
const UDP_MAX int = 1232

const OPT_SIZE int = 11
const QUERY_MAX int = 12 + 255 + 4 + OPT_SIZE

-- RFC 1035 sections 4.1 and 4.2. One recursive A query, sent to the
-- lease's resolver. The caller authenticates the original TLS name.
fn question name str, id arr 2 byte, edns bool -> buffer QUERY_MAX byte = {
  var msg = buffer QUERY_MAX byte
  if !x509.dnsname name then return msg
  var h = arr 12 byte
  store h 0 id
  h[2] = 1
  h[5] = 1
  if edns then h[11] = 1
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
  if !edns then return msg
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

type Answer = enum#byte Ignore#0 | Failed#1 | Resolved#2 | RetryPlain#3

-- Both names are expanded wire names. A zone can start at any label.
fn inzone host str, zone str -> bool = {
  var p = 0
  while host.len - p > zone.len { p = p + 1 + int host[p] }
  x509.equal host[p..host.len] zone
}

-- RFC 6891 section 6.1.2. Skip each option's code, length and opaque data.
fn options data str -> bool = {
  var p = 0
  while p < data.len {
    if data.len - p < 4 then return false
    p = p + 4 + word data (p + 2)
  }
  p == data.len
}

-- RFC 2308 section 2.2 and RFC 6891 section 7. For NOERROR the answer
-- section has been consumed and host is the final CNAME target. Error
-- replies can also have answer records, which still precede Authority.
fn negative msg str, start int, host str, edns bool -> Answer = {
  let rcode = msg[3] & 15
  var result = if rcode == 0 then Ignore else if rcode == 1 && edns then RetryPlain else Failed
  var allowopt = edns
  let additional = word msg 6 + word msg 8
  var p = start
  let first = if rcode == 0 then word msg 6 else 0
  for i in first..additional + word msg 10 {
    let record = p
    if let owner = name msg p then {
      if p + 10 > msg.len then return Ignore
      let kind = word msg p
      let end = p + 10 + word msg (p + 8)
      if end > msg.len then return Ignore
      if kind == 41 then {
        if rcode == 0 then {
          if !allowopt || i < additional || msg[record] != 0 || word msg (p + 4) != 0 || !options msg[p + 10..end] then return Ignore
          allowopt = false
        } else if i >= additional && result == RetryPlain then result = Failed
      } else if rcode == 0 && i < additional && kind == 6 && word msg (p + 2) == 1 then {
        p = p + 10
        for _ in 0..2 { if let _ = name msg[0..end] p then { } else return Ignore }
        if end - p != 20 then return Ignore
        if inzone host owner then result = Failed
      }
      p = end
    } else return Ignore
  }
  if p == msg.len then result else Ignore
}

fn answer msg str, query str, ip ref arr 4 byte -> Answer = {
  if query.len < 18 || msg.len < 12 || msg.len > UDP_MAX || msg[0] != query[0] || msg[1] != query[1] || msg[2] & 0xf8 != 0x80 then return Ignore
  let edns = query[11] != 0
  let questionend = query.len - (if edns then OPT_SIZE else 0)
  if questionend < 18 then return Ignore
  let rcode = msg[3] & 15
  if word msg 4 == 0 && rcode == 1 && msg[2] & 2 == 0 then return negative msg 12 "" edns
  if word msg 4 != 1 then return Ignore
  var p = 12
  if let echoed = name msg p then {
    if !x509.equal echoed query[12..questionend - 4] || p + 4 > msg.len || word msg p != 1 || word msg (p + 2) != 1 then return Ignore
    p = p + 4
    if msg[2] & 2 != 0 then return Failed
    if rcode == 1 || rcode == 3 then return negative msg p echoed edns
    if rcode != 0 then return Ignore
    var owner = echoed
    let start = p
    let answers = word msg 6
    var remaining = answers
    loop {
      let before = remaining
      p = start
      for _ in 0..answers {
        if let actual = name msg p then {
          if p + 10 > msg.len then return Ignore
          let kind = word msg p
          let class = word msg (p + 2)
          let size = word msg (p + 8)
          p = p + 10
          if size > msg.len - p || kind == 41 then return Ignore
          if class == 1 && x509.equal owner actual then {
            if kind == 1 then {
              if size != 4 then return Ignore
              for i in 0..4 { ip[i] = msg[p + i] }
              return Resolved
            }
            if kind == 5 then {
              if remaining == 0 then return Ignore
              remaining = remaining - 1
              var end = p
              if let alias = name msg[0..p + size] end then {
                if end != p + size then return Ignore
                owner = alias
              } else return Ignore
            }
          }
          p = p + size
        } else return Ignore
      }
      if before == remaining then return negative msg p owner edns
    }
  }
  Ignore
}
