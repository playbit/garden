-- This client gets only the descriptor digest and the fixture's trust root.
-- The descriptor supplies both the length and digest of the second GET.
global bytes arr 32769 byte

fn fetch q ref std.quic.Service, ip arr 4 byte, origin ref std.http3.Origin, ca str, key arr 32 byte, size int -> bool = {
  use std.http3 std.quic
  let _, connection = quic.connect q ip origin.port origin.host "h3" ca
  var conn = try connection
  let control = try http3.control conn
  let _, opened = quic.firststream conn
  var stream = try opened
  if !http3.get stream origin key then return false
  let done, finish = channel u64 1
  let peer = go http3.peer.run conn control finish
  var body = http3.Body { reader = std.ap.Reader { deadline = monotime () + 15sec, idle = 5sec }, expected = size }
  var offset = 0
  loop {
    let n = http3.read body stream bytes[offset..bytes.len]
    if n < 0 then {
      let _ = send done (if body.wireerror == 0 then u64 0x100 else body.wireerror)
      let _ = await peer
      return false
    }
    if n == 0 then break
    offset = offset + n
  }
  let _ = send done (u64 0x100)
  if !try await peer then return false
  offset == size && std.ap.equal (sha256 bytes[0..offset]) key
}

fn run ip arr 4 byte, url str, ca str, id arr 32 byte = {
  var q = std.quic.service ()
  var origin = try std.http3.base url
  assert fetch q ip origin ca id 64
  assert std.ap.equal bytes[0..8] "GRDNBLB1"
  let size = load int bytes 8
  assert size == bytes.len - 1
  var digest = arr 32 byte
  for i in 0..32 { digest[i] = bytes[32 + i] }
  assert fetch q ip origin ca digest size
  print "h3client: descriptor and payload verified through FIN\n"
}
