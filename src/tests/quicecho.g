-- A pre-bulk provider closes a stream on an unknown opcode. Its ordinary
-- WRITE (wire value 4) rejects an empty body and accepts the next payload.
fn inlinepeer requests rchan arr byte, replies wchan arr byte -> bool = {
  for i in 0..2 {
    let r = try recv requests
    if r.len != 8 + i || load u32 r 0 != 4 || load u32 r 4 != 0 then return false
    if i == 1 && r[8] != 42 then return false
    let status = if i == 0 then std.quic.Invalid else std.quic.Ok
    if !send replies (encode std.quic.Header { std.quic.Write, status }) then return false
  }
  true
}

fn legacywrites = {
  use std.quic
  let out, requests = channel arr byte
  let replies, inbox = channel arr byte
  let peer = go inlinepeer requests replies
  var s = quic.Stream { out, inbox }
  assert !quic.haswritewindow s
  assert quic.write s "*" == quic.Ok
  assert try await peer
}

-- The host fixture provides a fresh address, ALPN and public trust anchor.
-- A second cell owns this caller and holds only the QUIC service endpoint.
fn run ip arr 4 byte, port u16, name str, alpn str, ca str = {
  use std.quic
  legacywrites ()
  var q = quic.service ()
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
