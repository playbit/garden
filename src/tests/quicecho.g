-- The host fixture provides a fresh address, ALPN and public trust anchor.
-- A second cell owns this caller and holds only the QUIC service endpoint.
fn run ip arr 4 byte, port u16, name str, alpn str, ca str = {
  var q = quic.service ()
  let status, conn = quic.connect q ip port name alpn ca
  assert status == quic.Ok
  var c = try conn
  let opened, channelend = quic.open c
  assert opened == quic.Ok
  var s = try channelend
  let data = "Garden QUIC stream"
  var written = quic.Again
  for i in 0..4096 {
    written = quic.write s data
    if written != quic.Again then break
  }
  assert written == quic.Ok
  var finished = quic.Again
  for i in 0..4096 {
    finished = quic.finish s
    if finished != quic.Again then break
  }
  assert finished == quic.Ok
  var n = 0
  for i in 0..4096 {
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
