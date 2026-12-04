-- This client gets only the descriptor digest and the fixture's trust root.
-- The descriptor supplies both the length and digest of the second GET.
global bytes arr 32769 byte

-- Hold the first real WRITE reply until the origin's STOP arrives. The GET
-- then sees the native provider's STREAM_RESET on its second HEADERS write.
fn stopafterprefix wire std.quic.Stream, requests rchan arr byte, replies wchan arr byte -> bool = {
  use std.quic
  var s = wire
  let prefix = try recv requests
  assert prefix.len > 8 && prefix[8] == 1 && quic.write s prefix[8..prefix.len] == quic.Ok
  let until = monotime () + 5sec
  while quic.sendstatus s == quic.Ok { assert monotime () < until }
  assert send replies (encode quic.Header { op = quic.Write })
  let block = try recv requests
  assert block.len > 8 && std.ap.equal block[0..8] (encode quic.Header { op = quic.Write })
  let status = quic.write s block[8..block.len]
  assert status == quic.StreamReset
  send replies (encode quic.Header { quic.Write, status })
}

fn fetch q ref std.quic.Service, ip arr 4 byte, origin ref std.http3.Origin, ca str, key arr 32 byte, size int, stop bool -> bool = {
  use std.http3 std.quic
  let _, connection = quic.connect q ip origin.port origin.host "h3" ca
  var conn = try connection
  let control = try http3.control conn
  let _, opened = quic.firststream conn
  var stream = try opened
  if stop then {
    let commands, requests = channel arr byte
    let replies, results = channel arr byte
    let relay = go stopafterprefix (quic.Stream { clone stream.out, clone stream.inbox }) requests replies
    var gated = quic.Stream { commands, results }
    assert http3.get gated origin key && try await relay
  } else if !http3.get stream origin key then return false
  let completed, peer = http3.peer.start conn control
  var done = completed
  var body = http3.Body { reader = std.ap.Reader { deadline = monotime () + 15sec, idle = 5sec }, expected = size }
  var offset = 0
  loop {
    let n = http3.read body stream bytes[offset..bytes.len]
    if n < 0 then {
      http3.peer.finish done (if body.wireerror == 0 then u64 0x100 else body.wireerror)
      let _ = await peer
      return false
    }
    if n == 0 then break
    offset = offset + n
  }
  let start = monotime ()
  http3.peer.finish done 0x100
  if !try await peer then return false
  print "h3client: completion " ((monotime () - start) / 1us) " us\n"
  offset == size && std.ap.equal (sha256 bytes[0..offset]) key
}

fn run ip arr 4 byte, url str, ca str, id arr 32 byte = {
  var q = std.quic.service ()
  var origin = try std.http3.base url
  assert fetch q ip origin ca id 64 true
  print "h3client: verified response after STOP during HEADERS write\n"
  assert fetch q ip origin ca id 64 false
  assert std.ap.equal bytes[0..8] "GRDNBLB1"
  let size = load int bytes 8
  assert size == bytes.len - 1
  var digest = arr 32 byte
  for i in 0..32 { digest[i] = bytes[32 + i] }
  assert fetch q ip origin ca digest size false
  print "h3client: descriptor and payload verified through FIN\n"
}
