-- This client gets only the descriptor digest and the fixture's trust root.
-- The descriptor supplies both the length and digest of the second GET.
global bytes arr 32769 byte

type Interruption = enum#byte Ordinary#0 | StopWrite#1 | LoseFin#2

-- Hold the last accepted WRITE reply until the origin's STOP or CLOSE
-- arrives. GET's next operation then sees the real provider status.
fn interrupted wire std.quic.Stream, requests rchan arr byte, replies wchan arr byte, mode Interruption -> bool = {
  use std.quic
  var s = wire
  let count = if mode == StopWrite then 1 else 2
  for i in 0..count {
    let part = try recv requests
    assert part.len > 8 && std.ap.equal part[0..8] (encode quic.Header { op = quic.Write })
    assert quic.write s part[8..part.len] == quic.Ok
    if i + 1 == count then {
      let until = monotime () + 5sec
      while quic.sendstatus s == quic.Ok { assert monotime () < until }
    }
    assert send replies (encode quic.Header { op = quic.Write })
  }
  let next = try recv requests
  if mode == StopWrite then {
    assert next.len > 8 && std.ap.equal next[0..8] (encode quic.Header { op = quic.Write })
    let status = quic.write s next[8..next.len]
    assert status == quic.StreamReset
    return send replies (encode quic.Header { quic.Write, status })
  }
  assert std.ap.equal next (encode quic.Header { op = quic.Fin })
  let status = quic.finish s
  assert status == quic.Lost
  send replies (encode quic.Header { quic.Fin, status })
}

fn fetch q ref std.quic.Service, ip arr 4 byte, origin ref std.http3.Origin, ca str, key arr 32 byte, size int, mode Interruption -> bool = {
  use std.http3 std.quic
  let _, connection = quic.connect q ip origin.port origin.host "h3" ca
  var conn = try connection
  let control = try http3.control conn
  let _, opened = quic.firststream conn
  var stream = try opened
  if mode != Ordinary then {
    let commands, requests = channel arr byte
    let replies, results = channel arr byte
    let relay = spawn coro interrupted (quic.Stream { clone stream.out, clone stream.inbox }) requests replies mode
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
  if offset != size || !std.ap.equal (sha256 bytes[0..offset]) key then return false
  if mode == Ordinary then {
    -- Keep SETTINGS and the critical streams across the key update.
    if !http3.peer.check done then return false
    var second = try http3.peer.next done
    if !http3.get second origin key then return false
    var response = http3.Body { reader = std.ap.Reader { deadline = monotime () + 15sec, idle = 5sec }, expected = size }
    var used = 0
    loop {
      let n = http3.read response second bytes[used..bytes.len]
      if n < 0 then return false
      if n == 0 then break
      used = used + n
    }
    if used != size || !std.ap.equal (sha256 bytes[0..used]) key then return false
    print "h3_client: verified second GET on the same connection\n"
  }
  let start = monotime ()
  if mode == Ordinary then {
    assert !http3.peer.check done
  } else http3.peer.finish done 0x100
  if !try await peer then return false
  print "h3_client: completion " ((monotime () - start) / 1us) " us\n"
  true
}

fn run startup wchan std.quic.Request, ip arr 4 byte, url str, ca str, id arr 32 byte = {
  var q = std.quic.Service { startup }
  var origin = try std.http3.base url
  assert fetch q ip origin ca id 64 StopWrite
  print "h3_client: verified response after STOP during HEADERS write\n"
  assert fetch q ip origin ca id 64 LoseFin
  print "h3_client: verified queued response after CLOSE before request FIN\n"
  assert std.ap.equal bytes[0..8] "GRDNBLB1"
  let size = load int bytes 8
  assert size == bytes.len - 1
  var digest = arr 32 byte
  for i in 0..32 { digest[i] = bytes[32 + i] }
  assert fetch q ip origin ca digest size Ordinary
  print "h3_client: descriptor and payload verified through FIN\n"
}
