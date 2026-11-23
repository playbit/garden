-- The host fixture provides a fresh address, ALPN and public trust anchor.
-- A second cell owns this caller and holds only the QUIC service endpoint.
fn run ip arr 4 byte, port u16, name str, alpn str, ca str = {
  var q = std.quic.service ()
  var scope = arr 32 byte
  scope[0] = 1
  for i in 0..2 {
    let host = if i == 0 then "bad_name" else "wrong.garden.test"
    let expected = if i == 0 then std.quic.Invalid else std.quic.Verify
    let refused, connection, stream = std.quic.connectopen q ip port host alpn ca scope "prefix"
    assert refused == expected
    if let c = connection then panic "refused peer returned a connection"
    if let s = stream then panic "refused peer returned a stream"
  }
  let status, conn = std.quic.connect q ip port name alpn ca
  assert status == std.quic.Ok
  var c = try conn
  let opened, channelend = std.quic.open c
  assert opened == std.quic.Ok
  var s = try channelend
  let data = "Garden QUIC stream"
  var written = std.quic.Again
  for i in 0..4096 {
    written = std.quic.write s data
    if written != std.quic.Again then break
  }
  assert written == std.quic.Ok
  var finished = std.quic.Again
  for i in 0..4096 {
    finished = std.quic.finish s
    if finished != std.quic.Again then break
  }
  assert finished == std.quic.Ok
  var n = 0
  for i in 0..4096 {
    let r = std.quic.read s
    if r.status == std.quic.Eof then {
      assert n == data.len
      print "quic caller: PASS gecho\n"
      return
    }
    if r.status != std.quic.Again then {
      assert r.status == std.quic.Ok && r.bytes.len > 0 && r.bytes.len <= data.len - n
      for b in r.bytes {
        assert b == data[n]
        n = n + 1
      }
    }
  }
  panic "QUIC echo deadline"
}
