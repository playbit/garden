-- RFC 9001 section 5.8. The public Retry key protects the original
-- destination CID and the complete Retry packet preceding its tag.
type Header = rec
  dest int,
  destlen int,
  src int,
  srclen int,
  token int

fn header data str -> opt Header = {
  if data.len < 24 || data.len > 1452 || data[0] >> 4 != 15 then return None
  var p = 1
  if tls.take data p 4 != 1 then return None
  let n = tls.take data p 1
  if n > 20 || p + n >= data.len - 16 then return None
  let d = p
  p = p + n
  let m = tls.take data p 1
  if m > 20 || p + m >= data.len - 16 then return None
  Some Header { d, n, p, m, p + m }
}

fn valid data str, original str -> bool = {
  if data.len < 24 || data.len > 1452 || original.len > 20 then return false
  var key = arr 16 byte
  var iv = arr 12 byte
  crypto.putbe key[0..8] 0xbe0c690b9f66575a
  crypto.putbe key[8..16] 0x1d766b54e368c84e
  crypto.putbe iv[0..8] 0x461599d35d632bf2
  crypto.putbe iv[8..12] 0x239825bb
  var k = crypto.Keys { cipher = crypto.schedule key, iv = iv }
  var pseudo = arr 1473 byte
  var p = 1
  pseudo[0] = byte original.len
  tls.append pseudo p original
  tls.append pseudo p data[0..data.len - 16]
  let tag = crypto.tag k 0 pseudo[0..p] ""
  var diff = byte 0
  for i in 0..16 { diff = diff | tag[i] ^ data[data.len - 16 + i] }
  diff == 0
}
