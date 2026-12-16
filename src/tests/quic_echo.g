-- The host fixture provides a fresh address, ALPN and public trust anchor.
-- A second cell owns this caller and holds only the QUIC service endpoint.
fn run startup wchan std.quic.Request, ip arr 4 byte, port u16, name str, alpn str, ca str = {
  use std.quic
  var q = quic.Service { startup }
  var scope = arr 32 byte
  scope[0] = 1
  for i in 0..2 {
    let host = if i == 0 then "bad_name" else "wrong.garden.test"
    let expected = if i == 0 then quic.Invalid else quic.Verify
    let refused, connection, stream = quic.connectopen q ip port host alpn ca scope "prefix"
    assert refused == expected
    if let _ = connection then panic "refused peer returned a connection"
    if let _ = stream then panic "refused peer returned a stream"
  }
  let status, conn = quic.connect q ip port name alpn ca
  assert status == quic.Ok
  var c = try conn
  let opened, channelend = quic.open c
  assert opened == quic.Ok
  var s = try channelend
  try send s.out (encode quic.Header { op = quic.WaitRead })
  try send s.out (encode quic.Header { op = quic.Interrupt })
  let reply = try recv s.inbox
  let header = try decode quic.Header reply
  assert header.op == quic.WaitRead && header.status == quic.Again
  try send s.out (encode quic.Header { op = quic.Interrupt })
  let data = "Garden QUIC stream"
  var written = quic.Again
  for _ in 0..4096 {
    written = quic.write s data
    if written != quic.Again then break
  }
  assert written == quic.Ok
  var finished = quic.Again
  for _ in 0..4096 {
    finished = quic.finish s
    if finished != quic.Again then break
  }
  assert finished == quic.Ok
  var n = 0
  for _ in 0..4096 {
    let r = quic.read s
    if r.status == quic.Eof then {
      assert n == data.len
      print "quic caller: PASS gecho\n"
      return
    }
    if r.status != quic.Again then {
      assert r.status == quic.Ok && r.bytes.len > 0 && r.bytes.len <= data.len - n
      for b in r.bytes {
        assert b == data[n]
        n = n + 1
      }
    }
  }
  panic "QUIC echo deadline"
}
