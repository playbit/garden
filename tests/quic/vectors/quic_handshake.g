-- Full handshake from an independent Go crypto/tls QUICServer. Go
-- accepted the client Finished and emitted the traffic secrets below.
-- The certificate is public and its fixed test clock is epoch 1800000000.
-- tests/quic/peer/transcripts regenerates these after a ClientHello change.
const APC str = "d5167d657dc35355c5cb5c7d0929930dd58d94af2e0a30828ca228bd85dfb344"

const APS str = "518b357d79116ed72e2c22244d1aa8af095fd71d997b7854fcb7fd1c76f2a776"
const CA str = "3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b65700321006507933522a61c4b645a853e2018bd2f37911af4a83c7b7ca1301d6530bcad43a31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b65700341001d78d38aff771439812a8104445d715fa33fe2cb121f52d4c6b387c63547db4b37e5c9c33bf399137048c6b114ed077c04ec06c9f71d43ee1bb2e8d33450a50b"
const CLIENT str = "010000e8030300000000000000000000000000000000000000000000000000000000000000000000021301010000bd0000000e000c0000096c6f63616c686f7374000a00060004001d0017000d000800060403050308070010000700050474657374002b00030203040033006b0069001d00208520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a00170041046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f50039000a0f086162636465666768002d00020101"
const FINISHED str = "14000020ba69977bb2003b3e4339d7bfa14c80d0308381ecfe805e6b8dd7e2bce15c12d0"
const FLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102000000000b0000d4000000d00000cb3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b65700321006507933522a61c4b645a853e2018bd2f37911af4a83c7b7ca1301d6530bcad43a31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b65700341001d78d38aff771439812a8104445d715fa33fe2cb121f52d4c6b387c63547db4b37e5c9c33bf399137048c6b114ed077c04ec06c9f71d43ee1bb2e8d33450a50b00000f00004408070040ded26db4be272c7294522260414493b527abd2732401a041ec66157e77d2b7ad30cf1ccc6164085b66be61164f1842fc81fec192db082002223a16baa8af6d0b140000203b7da596e2c5281cf210cf038f9df15e7346c3554a0ac64e0a93512db230a561"
const HSC str = "7cd2bc1db47663fc5185c7a6399edcdc2c485531127ebe99854d48f09fb4ee80"
const HSS str = "ac18856af49e321540c0fde6b1a657c1e04bf7337690e3dbb20d3389ac200eda"
const SERVER str = "020000560303f75bf8758ba7846f1aebce5653a0e49028f87103e3b62e911201a2dd98f4e61f00130100002e002b0002030400330024001d0020feddf6ece51f17458c6c3cfe68dac31c239ca55d67a0eec179d6ebf502d2a002"

fn decode encoded str -> arr byte = {
  var out = copy encoded[0..encoded.len / 2]
  quic_crypto.unhex encoded out
  out
}

fn keys received ref std.quic.crypto.Keys, encoded str -> bool = {
  let want = std.quic.crypto.traffic (decode encoded)
  quic_crypto.same received.cipher want.cipher && quic_crypto.same received.iv want.iv && quic_crypto.same received.hp want.hp
}

-- Keep the original session alive while a second transport resumes it.
global cold std.quic.handshake.State

-- A GREASE extension and the QUIC early_data sentinel on an authenticated
-- ticket keep the connection open. The next ticket carries a bad sentinel.
fn run mode int = {
  let s = ref cold
  let random = arr 32 byte
  let scalar = decode "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
  var ca = decode CA
  if mode == 3 then ca[ca.len - 1] = ca[ca.len - 1] ^ 1
  var pscalar = arr 32 byte
  pscalar[31] = 1
  var cached = std.quic.handshake.Ticket { }
  let hello = std.quic.handshake.begin s random scalar pscalar "localhost" "test" ca (decode "0f086162636465666768") "12345678" cached 1800000000 0 false
  assert quic_crypto.same hello (decode CLIENT)
  let server = decode SERVER
  var flight = decode FLIGHT
  let scid = "ABCDEFGH"
  let now = if mode == 7 then 1800007200 else 1800000000
  if mode == 8 then assert std.quic.handshake.feed s std.quic.packet.Initial (server.len + 1) "x" scid now 0
  assert std.quic.handshake.feed s std.quic.packet.Initial 3 server[3..server.len] scid now 0
  assert !s.hsready
  let initial = std.quic.handshake.feed s std.quic.packet.Initial 0 server[0..15] scid now 0
  if mode == 8 then {
    assert !initial && s.error == std.quic.errors.PROTOCOL_VIOLATION
    return
  }
  assert initial
  assert s.hsready && !s.verified
  assert keys s.hsread HSS && keys s.hswrite HSC
  if mode == 9 then {
    assert !std.quic.handshake.feed s std.quic.packet.Initial server.len "x" scid now 0
    assert s.error == std.quic.errors.PROTOCOL_VIOLATION
    return
  }
  if mode == 10 then assert std.quic.handshake.feed s std.quic.packet.Handshake (flight.len + 1) "x" scid now 0
  if mode == 1 then flight[flight.len - 1] = flight[flight.len - 1] ^ 1
  if mode == 2 then flight[flight.len - 37] = flight[flight.len - 37] ^ 1
  if mode == 4 then flight[34] = flight[34] ^ 1
  if mode == 6 then flight[13] = flight[13] ^ 1
  assert std.quic.handshake.feed s std.quic.packet.Handshake 39 flight[39..flight.len] scid now 0
  if mode == 5 then flight[40] = flight[40] ^ 1
  let ok = std.quic.handshake.feed s std.quic.packet.Handshake 0 flight[0..45] scid now 0
  if mode == 10 then {
    assert !ok && s.error == std.quic.errors.PROTOCOL_VIOLATION
    return
  }
  if mode == 11 then {
    assert ok && !std.quic.handshake.feed s std.quic.packet.Handshake flight.len "x" scid now 0
    assert s.error == std.quic.errors.PROTOCOL_VIOLATION
    return
  }
  if mode != 0 then {
    assert !ok && s.failed && !s.verified
    if mode < 4 || mode == 6 || mode == 7 then assert s.failedverify
    if mode == 1 || mode == 2 then assert s.error == 0x133
    if mode == 3 then assert s.error == 0x130
    if mode == 4 then assert s.error == 8
    if mode == 5 then assert s.error == 10
    if mode == 6 then assert s.error == 0x178
    if mode == 7 then assert s.error == 0x12d
    return
  }
  assert ok && s.verified
  assert quic_crypto.same s.clientflight[0..s.clientsize] (decode FINISHED)
  assert keys s.app.read APS && keys s.app.write APC
  assert s.params.bidilocal == 16 && s.params.bidiremote == 32 && s.params.data == 300 && s.params.streams == 2
  assert s.params.maxackdelayms == 25 && s.params.ackdelayexponent == 3
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 flight scid now 0
  quic_resumption.run s now
  var ticket = decode "0400001c0000003c00000000000001aa000e0a0a00020102002a0004ffffffff"
  assert std.quic.handshake.feed s std.quic.packet.Application 0 ticket scid now 0
  assert s.verified && !s.failed
  ticket[ticket.len - 1] = 0
  assert !std.quic.handshake.feed s std.quic.packet.Application ticket.len ticket scid now 0
  assert s.error == std.quic.errors.PROTOCOL_VIOLATION
  assert std.quic.handshake.ticket s (decode "0000003c00000000000001aa00050a0a000201") now 0 == std.quic.errors.alert 50
  assert std.quic.handshake.ticket s (decode "0000003c00000000000001aa0010002a0004ffffffff002a0004ffffffff") now 0 == std.quic.errors.alert 50
}

-- The first rebase is by 8170 bytes. A hole and already received bytes
-- survive that unaligned shift; retransmissions can span the delivered base.
fn ticketwindow = {
  let s = ref cold
  s = std.quic.handshake.State { verified = true }
  let level = std.quic.packet.Application
  let one = decode "0400000f0000003c00000000000002aabb0000"
  var pair = arr 38 byte
  for i in 0..one.len {
    pair[i] = one[i]
    pair[i + one.len] = one[i]
  }
  let base = 430 * one.len
  for i in 0..430 { assert std.quic.handshake.feed s level (i * one.len) one "" 0 0 }
  assert std.quic.handshake.feed s level (base + 7) one[7..15] "" 0 0
  assert std.quic.handshake.feed s level (base + one.len + 4) one[4..12] "" 0 0
  assert std.quic.handshake.feed s level (base - 2) pair[one.len - 2..one.len + 10] "" 0 0
  assert std.quic.handshake.feed s level (base + 13) one[13..19] "" 0 0
  assert std.quic.handshake.feed s level 0 one "" 0 0
  assert std.quic.handshake.feed s level (base + one.len) one[0..6] "" 0 0
  assert std.quic.handshake.feed s level (base + one.len + 12) one[12..19] "" 0 0
  for i in 432..900 { assert std.quic.handshake.feed s level (i * one.len) one "" 0 0 }
  let end = 900 * one.len
  assert s.tbase + s.tused == end
  assert std.quic.handshake.feed s level (end + 6) one[6..8] "" 0 0
  assert !std.quic.handshake.feed s level (end + 7) "x" "" 0 0
  assert s.failed && s.error == std.quic.errors.PROTOCOL_VIOLATION
}

-- A single maximum-size record can start at any offset. The CRYPTO frame
-- that completes it can also contain a subsequent record.
fn fullticket = {
  let s = ref cold
  s = std.quic.handshake.State { verified = true }
  let level = std.quic.packet.Application
  let small = decode "0400000f0000003c00000000000002aabb0000"
  var large = arr 8192 byte
  large[0] = 4
  large[2] = 31
  large[3] = 252
  large[13] = 31
  large[14] = 239
  var tail = arr 21 byte
  for i in 0..small.len { tail[2 + i] = small[i] }
  assert std.quic.handshake.feed s level 0 small "" 0 0
  assert std.quic.handshake.feed s level small.len large[0..500] "" 0 0
  assert std.quic.handshake.feed s level (small.len + 500) large[500..8190] "" 0 0
  assert std.quic.handshake.feed s level (small.len + 8190) tail "" 0 0
  assert s.tbase + s.tused == large.len + 2 * small.len
}

fn parameters = {
  let state = ref cold
  state = std.quic.handshake.State { }
  state.originalsize = 8
  for i in 0..8 { state.original[i] = byte 49 + byte i }
  let token = "000102030405060708090a0b0c0d0e0f"
  assert std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480210000102030405060708090a0b0c0d0e0f") "ABCDEFGH"
  assert state.params.hastoken && quic_crypto.same state.params.token (decode token)
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480200") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480f084142434445464748") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f084142434445464748030101") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480a0115") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647481000") "ABCDEFGH"
  -- Unknown parameter IDs consume no slots or state. A duplicate known
  -- ID is still detected on the far side of a long extension sequence.
  var many = arr 512 byte
  var p = 0
  std.quic.tls.append many p (decode "00083132333435363738")
  for n in 0..90 {
    std.quic.packet.put many p (64 + n)
    std.quic.packet.put many p 1
    std.quic.tls.put many p 1 n
  }
  std.quic.tls.append many p (decode "0f084142434445464748")
  assert std.quic.handshake.transportparams state many[0..p] "ABCDEFGH"
  std.quic.tls.append many p (decode "00083132333435363738")
  assert !std.quic.handshake.transportparams state many[0..p] "ABCDEFGH"
  var server = decode SERVER
  let hrr = decode "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c"
  for i in 0..32 { server[6 + i] = hrr[i] }
  var alert = 0
  var resumed = false
  var keys = std.quic.tls.Ephemeral { }
  if std.quic.tls.serverhello server[4..server.len] keys false resumed alert then assert false
  assert alert == 47
}

fn clientcertificate = {
  use std.quic.handshake std.quic.packet std.quic.errors
  let s = ref cold
  -- One unrecognized extension and signature_algorithms with Ed25519.
  let request = decode "0d00001000000dfafa000101000d000400020807"
  s.phase = 3
  s.requested = false
  s.used = 0
  assert handshake.message s packet.Handshake request "" 0 0
  assert s.phase == 3 && s.requested && s.used == request.len
  assert !handshake.message s packet.Handshake request "" 0 0 && s.error == errors.alert 10
  s.phase = 5
  s.resumed = true
  s.authuntil = 10
  s.authdeadline = 10
  assert !handshake.message s packet.Handshake request "" 0 0 && s.error == errors.alert 10
  assert !handshake.certrequest s (decode "000000") && s.error == errors.alert 109
  assert !handshake.certrequest s (decode "01000000") && s.error == errors.alert 47
  assert !handshake.certrequest s (decode "000007000d0003000108") && s.error == errors.alert 50
  assert !handshake.certrequest s (decode "000010000d000400020807000d000400020403") && s.error == errors.alert 47
  assert !handshake.certrequest s (decode "00000400390000") && s.error == errors.alert 47

  -- Independent HMAC-SHA256 vector. Application keys stop at server
  -- Finished; the client MAC includes Certificate; resumption includes both.
  s.used = 0
  s.clientsize = 0
  for i in 0..32 {
    s.secrets.handshake[i] = byte i
    s.secrets.client[i] = byte (32 + i)
    s.secrets.server[i] = byte (64 + i)
  }
  assert handshake.record s "fixture transcript"
  assert handshake.serverfinished s (decode "14000020f6cfe7d2574ab767b7c5542e888d3fa1763ce813aace7dad4802435c16e2d45d")
  assert quic_crypto.same s.app.read.cipher[0..16] (decode "2260cebbae574d95e227dd8606065869")
  assert quic_crypto.same s.clientflight[0..s.clientsize] (decode "0b0000040000000014000020c00e20755e8d1924392ffb0820d537a7b5248a4ec92a2022d9a26040a4eefc06")
  assert quic_crypto.same s.resmaster (decode "8a716731c921ce360d43e3b09c10bb1642002d229aafd73ef27e51a3b0cd6444")
}

-- Protect with one endpoint's keys and parse with the other's. Packet
-- numbers cross two changes of phase, including out-of-order old data.
fn sendkey s ref std.quic.keys.State, n int -> arr byte = std.quic.packet.seal s.write std.quic.packet.Application s.phase n "CID" "" "" "abc" false

fn checkkey s ref std.quic.keys.State, frame str, expected int, now int -> bool = {
  var b = copy frame
  if let h = std.quic.packet.header b 3 then {
    var hdr = h
    if let o = std.quic.packet.application b hdr s expected now 10 8 then return quic_crypto.same b[o.offset..o.offset + o.length] "abc"
  }
  false
}

fn phases = {
  var client = std.quic.keys.State { }
  var server = std.quic.keys.State { }
  let a = quic_tls.b32 APC
  let b = quic_tls.b32 APS
  std.quic.keys.install client b a
  std.quic.keys.install server a b
  let first = sendkey server 1
  let old = sendkey server 2
  assert checkkey client first 0 100
  std.quic.keys.rotate server 5
  let updated = sendkey server 5
  var corrupt = copy updated[0..updated.len]
  corrupt[corrupt.len - 1] = corrupt[corrupt.len - 1] ^ 1
  assert !checkkey client corrupt 2 101 && !client.phase
  assert checkkey client updated 2 101 && client.phase
  assert checkkey server (sendkey client 8) 0 102
  assert checkkey client old 6 130
  assert !checkkey client old 6 131 && !client.retained
  std.quic.keys.rotate server 9
  assert checkkey client (sendkey server 9) 6 132 && !client.phase
  let limit = client.sendbase + std.quic.keys.PACKET_LIMIT
  assert !std.quic.keys.sendready client (limit - 1) (-1) false 300
  assert std.quic.keys.sendready client (limit - 1) client.sendbase true 300 && client.phase
}

-- Exercise every protected packet-number width at both sides of a GHASH
-- boundary. The tag authenticates the unprotected header through the PN.
fn widths = {
  use std.quic.packet std.quic.tls std.quic.crypto
  var key = crypto.traffic (quic_tls.b32 APC)
  for width in 1..5 {
    for size in 15..18 {
      var bytes = arr 80 byte
      var p = 0
      tls.put bytes p 1 (0x40 + width - 1)
      tls.append bytes p "CID"
      tls.put bytes p width 7
      for j in 0..size { bytes[p + j] = byte (j + 1) }
      let end = p + size + 16
      assert crypto.seal key 7 bytes[0..p] bytes[p..end]
      assert crypto.header key bytes[0..end] 4 false
      if let header = packet.header bytes[0..end] 3 then {
        var h = header
        if let o = packet.unprotect bytes[0..end] h key 7 then {
          assert o.number == 7 && o.offset == p && o.length == size
          for j in 0..size { assert bytes[p + j] == byte (j + 1) }
        } else assert false
      } else assert false
    }
  }
}

fn phaseorder = {
  use std.quic std.quic.keys std.quic.packet std.quic.transport
  std.quic.streams.clear conn.stream
  conn = transport.State { result = quic.Ok, peersize = 12, probe = -1 }
  conn.hs.verified = true
  quic.recovery.init conn.loss 1200
  conn.loss.confirmed = true
  let client = quic_tls.b32 APC
  let server = quic_tls.b32 APS
  keys.install conn.hs.app server client
  var peer = keys.State { }
  keys.install peer client server
  let ping = decode "01"
  transport.input conn (packet.seal peer.write packet.Application false 2 conn.local "" "" ping false) 0 0
  keys.rotate peer 4
  transport.input conn (packet.seal peer.write packet.Application true 4 conn.local "" "" ping false) 1 0
  assert conn.result == quic.Ok && conn.hs.app.phase
  transport.input conn (packet.seal peer.write packet.Application true 1 conn.local "" "" ping false) 2 0
  assert conn.result == quic.Lost && conn.closecode == quic.errors.KEY_UPDATE
}

fn usage = {
  use std.quic std.quic.transport std.quic.keys
  for space in 0..3 {
    std.quic.streams.clear conn.stream
    conn = transport.State { result = quic.Again, probe = -1, idle = 30000000000 }
    quic.recovery.init conn.loss 1200
    conn.hs.hsready = space == 1
    conn.earlyactive = space == 2
    conn.loss.spaces[space].next = keys.PACKET_LIMIT - 2
    assert transport.queue conn space (decode "01")
    assert (transport.drive conn 0).len > 0
    assert transport.queue conn space (decode "01")
    assert (transport.drive conn 1).len == 0 && conn.closecode == quic.errors.AEAD_LIMIT_REACHED
    assert (transport.drive conn 2).len > 0 && (transport.drive conn 3).len == 0
  }
  std.quic.streams.clear conn.stream
  conn = transport.State { result = quic.Ok }
  quic.recovery.init conn.loss 1200
  conn.hs.verified = true
  conn.invalidpackets = keys.INVALID_LIMIT - 2
  var packetkey = quic.crypto.traffic (quic_tls.b32 APC)
  let packet = quic.packet.seal packetkey quic.packet.Application false 0 conn.local "" "" "x" false
  transport.input conn packet 0 0
  assert conn.result == quic.Lost && conn.closecode == quic.errors.AEAD_LIMIT_REACHED
}

fn validationprobe = {
  use std.quic std.quic.transport std.quic.packet std.quic.recovery std.quic.history
  std.quic.streams.clear conn.stream
  conn = transport.State { result = quic.Again, probe = -1, idle = 30000000000 }
  recovery.init conn.loss 1200
  conn.hs.hsready = true
  conn.hs.hswrite = quic.crypto.traffic (quic_tls.b32 HSC)
  conn.loss.handshakekeys = true
  assert history.record conn.receive[0] 0 0
  conn.receive[0].pending = true
  for n in 0..10 { assert recovery.sent conn.loss 0 n 0 1200 true }
  assert (transport.drive conn 1000000).len == 0 && conn.receive[0].pending
  let probe = transport.drive conn 999000000
  if let h = packet.header probe 12 then {
    assert h.level == packet.Handshake && conn.loss.spaces[0].retired
    var header = h
    var bytes = copy probe[0..probe.len]
    if let p = packet.unprotect bytes header conn.hs.hswrite 0 then {
      assert p.length == 1 && bytes[p.offset] == 1
    } else assert false
  } else assert false
}

global conn std.quic.transport.State

-- The peer opens stream credit after the handshake. The prefix has to
-- reach it even when the caller waits to claim stream 0 with OPEN.
fn prefixcredit = {
  let prefix = "prefix"
  std.quic.streams.clear conn.stream
  conn = std.quic.transport.State { result = std.quic.Ok, peersize = 12, probe = -1, idle = 30000000000, prefixid = -1, prefixsize = prefix.len }
  for i in 0..prefix.len { conn.prefix[i] = prefix[i] }
  conn.hs.verified = true
  conn.finishedsent = true
  let client = quic_tls.b32 APC
  let server = quic_tls.b32 APS
  var read = std.quic.crypto.traffic client
  var write = std.quic.crypto.traffic server
  std.quic.keys.install conn.hs.app server client
  std.quic.recovery.init conn.loss 1200
  conn.loss.confirmed = true
  std.quic.streams.init conn.stream
  std.quic.streams.configure conn.stream 65536 8192 8192 0
  assert (std.quic.transport.drive conn 1).len == 0 && conn.prefixid == -1
  let credit = std.quic.packet.seal write std.quic.packet.Application false 0 conn.local "" "" (decode "1201") false
  std.quic.transport.input conn credit 2 1800000000
  var sent = std.quic.transport.drive conn 2
  if let header = std.quic.packet.header sent 12 then {
    var h = header
    if let o = std.quic.packet.unprotect sent h read 0 then {
      let body = sent[o.offset..o.offset + o.length]
      var p = 0
      assert std.quic.packet.number body p == 2
      for _ in 0..4 { assert std.quic.packet.number body p == 0 }
      assert std.quic.packet.number body p == 14
      assert std.quic.packet.number body p == 0
      assert std.quic.packet.number body p == 0
      assert std.quic.packet.number body p == prefix.len
      assert quic_crypto.same body[p..body.len] prefix
    } else assert false
  } else assert false
  let status, id = std.quic.transport.open conn
  assert status == std.quic.Ok && id == 0 && (std.quic.transport.drive conn 3).len == 0
}

-- Exercise the public binding with the opposite ordering. One CONNECT_OPEN
-- supplies the prefix and the same verified connection receives both OPENs.
fn firstopen = {
  let tx, rx = channel std.quic.Request
  let peer = spawn coro latecredit rx
  var service = std.quic.Service { tx }
  var scope = arr 32 byte
  scope[0] = 1
  let status, conn, stream = std.quic.connectopen service (arr 4 byte) 443 "localhost" "test" "ca" scope "prefix"
  assert status == std.quic.Ok
  let _ = try conn
  let _ = try stream
  assert try await peer
}

fn latecredit requests rchan std.quic.Request -> bool = {
  let q = try recv requests
  let end = int q.namesize + int q.alpnsize + int q.casize
  assert q.head.op == std.quic.ConnectOpen && q.body[end] == 6 && quic_crypto.same q.body[end + 34..end + 40] "prefix"
  let commands, opens = channel arr byte
  let replies, offers = channel std.quic.StreamOffer
  assert send q.reply (std.quic.ConnOffer { head = std.quic.Header { op = q.head.op }, out = Some commands, inbox = Some offers })
  for i in 0..2 {
    let request = try recv opens
    assert quic_crypto.same request (encode std.quic.Header { op = std.quic.Open })
    if i == 0 then {
      assert send replies (std.quic.StreamOffer { head = std.quic.Header { std.quic.Open, std.quic.Again } })
    } else {
      let out, _ = channel arr byte
      let _, inbox = channel arr byte
      assert send replies (std.quic.StreamOffer { head = std.quic.Header { op = std.quic.Open }, out = Some out, inbox = Some inbox })
    }
  }
  true
}

-- Each case seals one peer packet, drives the service, opens the close
-- with independent read keys, and checks the exact wire code and frame.
fn wireclose level std.quic.packet.Level, hex str, expected int, frame int, verify bool = {
  std.quic.streams.clear conn.stream
  conn = std.quic.transport.State { result = std.quic.Again, peersize = 12, probe = -1 }
  let client = quic_tls.b32 APC
  let server = quic_tls.b32 APS
  var read = std.quic.crypto.traffic client
  var write = std.quic.crypto.traffic server
  std.quic.recovery.init conn.loss 1200
  std.quic.streams.init conn.stream
  std.quic.streams.configure conn.stream 65536 8192 8192 4
  assert std.quic.streams.open conn.stream == 0
  if level == std.quic.packet.Application then {
    std.quic.keys.install conn.hs.app server client
    conn.hs.verified = true
    conn.result = std.quic.Ok
  } else if level == std.quic.packet.Handshake then {
    conn.initialread = std.quic.crypto.initial "clientid" true
    let initial = std.quic.packet.seal conn.initialread std.quic.packet.Initial false 0 conn.local conn.peer[0..12] "" (decode "01") false
    std.quic.transport.input conn initial 0 1800000000
    assert conn.firstpeer && conn.initialpeersize == 12
    conn.hs.hsready = true
    conn.hs.hsread = write
    conn.hs.hswrite = read
    conn.hs.phase = if verify then 3 else 2
  } else {
    conn.initialread = write
    conn.initialwrite = read
    conn.hs.phase = 1
  }
  let bytes = decode hex
  let packet = std.quic.packet.seal write level false 0 conn.local conn.peer[0..12] "" bytes false
  std.quic.transport.input conn packet 1 1800000000
  let verdict = if verify then std.quic.Verify else std.quic.Lost
  assert std.quic.transport.status conn == verdict
  std.quic.transport.input conn packet 2 1800000000
  std.quic.transport.close conn
  var close = std.quic.transport.drive conn 3
  assert std.quic.transport.status conn == verdict && close.len > 0
  if let header = std.quic.packet.header close 12 then {
    assert header.level == level
    var h = header
    if let o = std.quic.packet.unprotect close h read 0 then {
      let body = close[o.offset..o.offset + o.length]
      var i = 0
      assert std.quic.packet.number body i == 28
      assert std.quic.packet.number body i == expected
      assert std.quic.packet.number body i == frame
      assert std.quic.packet.number body i == 0
      for j in i..body.len { assert body[j] == 0 }
    } else assert false
  } else assert false
  std.quic.transport.close conn
  assert (std.quic.transport.drive conn 4).len == 0 && std.quic.transport.status conn == verdict
}

-- One syntactically framed certificate carrying an invalid DER byte.
fn errors = {
  let app = std.quic.packet.Application
  wireclose app "0e00a00000000161" 3 14 false
  wireclose app "0802" 5 8 false
  wireclose app "0811" 4 8 false
  wireclose app "0b0001780f000200" 6 15 false
  wireclose app "41ff" 7 511 false
  wireclose app "0a0001" 7 10 false
  wireclose app "4001" 10 1 false
  wireclose app "0206000000" 10 2 false
  wireclose app "06000418000000" 0x10a 6 false
  wireclose app "0600040d000000" 10 6 false
  wireclose app "06000404002000" 13 6 false
  wireclose app "06800020000100" 13 6 false
  wireclose std.quic.packet.Initial "0a0000" 10 10 false
  wireclose std.quic.packet.Handshake "06800100000100" 13 6 false
  wireclose std.quic.packet.Handshake "06000e0b00000a00000006000001000000" 0x12a 6 true
}

-- RFC 5903 section 8.1. Both the public point and shared X coordinate.
fn agreement = {
  let k = decode "c88f01f510d9ac3f70a292daa2316de544e9aab8afe84049c62a9c57862d1433"
  let pub = decode "04dad0b65394221cf9b051e1feca5787d098dfe637fc90b9ef945d0c37725811805271a0461cdb8252d61f1c456fa3e59ab1f45b33accf5f58389e0577b8990bb3"
  var peer = decode "04d12dfb5289c8d4f81208b70270398c342296970a0bccb74c736fc7554494bf6356fbf3ca366cc23e8157854c13c58d6aac23f046ada30f8353e74f33039872ab"
  if let share = std.quic.p256dh.share k then { assert quic_crypto.same share pub } else assert false
  var shared = arr 32 byte
  assert std.quic.p256dh.agree k peer shared
  assert quic_crypto.same shared (decode "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de")
  let n = decode "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"
  assert !std.quic.p256dh.valid n && !std.quic.p256dh.valid (arr 32 byte)
  let last = decode "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550"
  let negbase = decode "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296b01cbd1c01e58065711814b583f061e9d431cca994cea1313449bf97c840ae0a"
  if let share = std.quic.p256dh.share last then {
    assert quic_crypto.same share negbase
  } else assert false
  peer[64] = peer[64] ^ 1
  assert !std.quic.p256dh.agree k peer shared
  peer[0] = 2
  assert !std.quic.p256dh.agree k peer shared
}

-- RFC 10024 section 4, with the NIST/Go ML-KEM vector and RFC 7748
-- Alice/Bob X25519 pair. Expected hashes use an independent TLS encoding
-- and HKDF-SHA256 over Go's encapsulated secret followed by the DH result.
fn hybridclient s ref std.quic.handshake.State, cached ref std.quic.handshake.Ticket -> arr byte = {
  let scalar = decode "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
  std.quic.handshake.begin s (arr 32 byte) scalar (decode "662f991d44c84d2580dd89393968ec2ddd33b905195c3596ec5293cd714f78cbc843f5583d31b7593c28859da3a127764d124352b6a7cc5b87d74ffc22894e05") "localhost" "garden-ap/3" "anchor" (decode "0f086162636465666768") "12345678" cached 10 0 true
}

fn hybrid = {
  use std.quic.tls std.quic.handshake std.quic.packet std.quic.errors
  let s = ref conn.hs
  assert tls.requireshybrid "garden-ap/3"
  assert !tls.requireshybrid "h3" && !tls.requireshybrid "garden-ap/30"
  var cached = handshake.Ticket { }
  let client = hybridclient s cached
  assert client.len == 1356 && quic_crypto.same (sha256 client) (decode "bad6320bfd3f350c7b24add56bf5edf794ad4ba6fe6d36b74409bc6f6a775631")

  var server = arr 1178 byte
  var p = 0
  tls.append server p (decode "020004960303000000000000000000000000000000000000000000000000000000000000000000130100046e002b000203040033046411ec0460")
  tls.append server p (decode "f15decdc8d488a9caf4edfc847736bfbe978e28263f463743b406ace52df1b9232c05b7f593e520c92db2e712bd50dedf408da7b307b507311d67a2113fb6e58f49ca445f841242ebb65f94990930d0a3cdb52b2c98a9c20f1cdd959aa953cd1fad6482b7a1e1e3699b22fa8f3b31ff8e59c566646c636e62f092b705b9f0bf7192f7796a2b67c73c1bc0963787c43f3ef15e766b80828db6578f3a8edfc343d784ece903c3bd2a09dfccb2197ee810849730ddeeb6ccc5de2ee7f11e546108565830cc0fbc57c8b8422c06f1ce22730e618e02d99cb4354ad97185505290cd5ac05cebcfb7d3112f4f7ac1ae39de7d6c6d71539b2f30797c6b21f7b7fd183b39fec62808c78dded7a8538471bebca94be4f55ada1b735e8b159bebed357db67c3794f5f7b1ddba852e2474c73b941216abc22e397340f0dc3d794cdb8a028b0de6fd860cfa96f0f0a8b03cb5f863d4a0f7bef7f3b8a47dd343752f13ca9c1b32f470afcf47deea7175a95d0d65408121bee77e4f6a285201fbc05e5db3a8b8acd7787834f9e0b6f6a19e9831a81c8d4a491d0524c4ed9050327f026a0c1763225d6d0581d49dcebd7073fa8f4c69d14cfdb69eed6721c3d69d1d55186693c48b79d538ef0e654e902db87c1b8dd70bcd9229ebafb419b349cd78127dd920eb0170f8abe3abef31b0568685fdcc3e0dd3322d8406154b935aa7bc1d6b98dc7abf85d126a72fc8c1c65788498e2410aecddef9eab7fdc6fd349ed8dea864dd43ca84f1e014c2259036cd007d44a121ac3244c57eddd83ac0176561cd6d1f548023e35ef71cf5be700cf649aa408b3dbcfe58acd507e93cd2d73c20343aa7e6a198e6f9fe9f863751d02d8fb6af254b54fa0a7adfd8cdf3a877950c4023ba37bc2b439907658d3c7fd7471848a5ff9536fbe23f427a072669dd633b82dbcac4f0f9bc962311ba160fb14c7e02567601830bb62d11dcdc9d70746f21bef512b1eb3db73cd6d08da433b722aa1b20ab5f9885166d0fa54b6ef71ca7eb3e443365856d534743286245b3c729f6713871dce75634520401a4569b310d318743c2ab16dfda9e2e96db96ae60377996f8edcc4a0cd875a8091280816dd837b6993dfd65e50ae8d7f1582aeec40f116d26b44235c8f8a969d35e05d3c3d799e59158aa29eabf944dc9fb69657e16791905409a9a2ac55dbf2681c22b08f5d64e29627da3711658f55e5cf123d3d74ab1a86afb7fef038eae7fc0a512711b08e5142554890abe4288605d596db1494d1fa2867faffd9df40a33481cbba63871a8486f7bad70d028136dbac9419a7ee5fb00a668afc0cd46d2046bc37cc247b4d86ae1571054eefed2d3b64490d6c8ee74a34ba9e039e5c800c0bec318576f167976168fa5db0dac027504a8716112534f32f6111da056c68d6d8715f21942fb8e6b36bb5d6564bdd550bad89fc79601c542741fdcee72a5f788035d3b6f12a566fca554e9de8e9c9077f76b88ce3f8e7e4788d976a4881e4124777c3dcb97bcac098723de2")
  tls.append server p (decode "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
  assert p == server.len
  -- An out-of-order tail extends beyond the old 1 KiB Initial buffer.
  assert handshake.feed s packet.Initial 1020 server[1020..p] "ABCDEFGH" 10 0 && !s.hsready
  assert handshake.feed s packet.Initial 0 server[0..1024] "ABCDEFGH" 10 0
  assert s.hsready && s.group == tls.X25519MLKEM768
  assert quic_crypto.same s.secrets.server (decode "5941a49038a45091e21a9ba50471b23bcf7b5ae8c22d9eb7a42c33dade151cbb")

  -- Same endpoint, ALPN, trust anchor and valid lifetime. Only a ticket
  -- issued under the required exchange may carry a PSK or early data.
  cached = handshake.Ticket { size = 1, scope = s.scope, early = true, issued = 10, validuntil = 20, authuntil = 20, authdeadline = 100 }
  for i in 0..3 {
    cached.group = if i == 0 then 0 else if i == 1 then 29 else tls.X25519MLKEM768
    let hello = hybridclient s cached
    assert hello.len >= client.len && s.offered == (i == 2) && s.earlyoffered == (i == 2)
    assert !handshake.feed s packet.Initial 0 (decode SERVER) "ABCDEFGH" 10 0
    assert !s.hsready && s.error == errors.alert 47
  }
}

-- Drop the first flight. A probe retransmits the missing first fragment.
-- A valid 1,100-byte Retry token leaves only small CRYPTO frames in
-- each new Initial. They must carry the very same hybrid ClientHello.
fn hybridretry cidlen int = {
  use std.quic std.quic.transport std.quic.packet
  var entropy = arr 152 byte
  for i in 0..entropy.len { entropy[i] = byte i }
  var ticket = std.quic.handshake.Ticket { }
  std.quic.streams.clear conn.stream
  assert transport.start conn "localhost" "garden-ap/3" "anchor" entropy 0 10 ticket "" == quic.Ok
  let hello = copy conn.hs.transcript[0..conn.hs.used]
  assert hello.len > 1200
  assert (transport.drive conn 0).len == 1200 && (transport.drive conn 0).len == 1200
  assert conn.work[0].pn == 0 && conn.work[1].pn == 1
  let timeout = transport.deadline conn
  assert timeout > 0 && (transport.drive conn timeout).len == 1200
  assert conn.work[0].pn == 2
  var retry = arr 1155 byte
  retry[0] = 0xff
  retry[4] = 1
  retry[5] = 12
  for i in 0..12 { retry[6 + i] = entropy[76 + i] }
  retry[18] = byte cidlen
  for i in 0..cidlen { retry[19 + i] = byte i }
  -- Independent AES-GCM tags with the public RFC 9001 section 5.8 key.
  let end = 19 + cidlen + 1100
  let tag = if cidlen == 20 then "c8b1b0d5b5f7a2979d7babfb1a0f8d34" else "d1570bfc105744047651f94b9a7da5c2"
  quic_crypto.unhex tag retry[end..end + 16]
  transport.input conn retry[0..end + 16] timeout 10
  assert conn.hs.retried && conn.tokensize == 1100 && conn.loss.spaces[0].next == 3
  var off = 0
  for i in 0..conn.work.len {
    let w = ref conn.work[i]
    if !w.live then break
    let frame = w.frame[0..w.size]
    var p = 0
    assert packet.number frame p == 6 && packet.number frame p == off
    let size = packet.number frame p
    assert size > 0 && size == w.size - p && size <= hello.len - off
    assert quic_crypto.same frame[p..w.size] hello[off..off + size]
    off = off + size
  }
  assert off == hello.len && (transport.drive conn timeout).len == 1200
  -- The first server Initial acknowledges packet 3 and selects its own
  -- 20-byte CID. All remaining queued fragments must fit that header.
  let servercid = "abcdefghijklmnopqrst"
  let ack = packet.seal conn.initialread packet.Initial false 0 conn.local servercid "" (decode "0203000000") false
  transport.input conn ack timeout 10
  assert conn.firstpeer && conn.peersize == servercid.len && conn.result == quic.Again
  var wire = transport.drive conn timeout
  var hdr = try packet.header wire 12
  assert quic_crypto.same wire[hdr.dcid..hdr.dcid + hdr.dlen] servercid
  let opened = try packet.unprotect wire hdr conn.initialwrite 4
  let w = ref conn.work[1]
  assert opened.number == 4 && w.pn == 4 && w.size <= opened.length
  assert quic_crypto.same wire[opened.offset..opened.offset + w.size] w.frame[0..w.size]
}

fn versionnegotiation = {
  use std.quic std.quic.transport
  std.quic.streams.clear conn.stream
  conn = transport.State { result = quic.Again, probe = -1 }
  conn.local[0] = 99
  conn.original[0] = 88
  conn.loss.spaces[0].next = 1
  var packet = arr 39 byte
  packet[0] = 0x80
  packet[5] = 12
  packet[6] = 99
  packet[18] = 12
  packet[19] = 88
  packet[34] = 2
  packet[38] = 1
  transport.input conn packet 1 0
  assert conn.result == quic.Again
  packet[38] = 3
  packet[19] = 77
  assert !transport.owns conn packet
  packet[19] = 88
  assert !transport.owns conn packet[0..38]
  conn.hs.retried = true
  assert !transport.owns conn packet
  conn.hs.retried = false
  conn.firstpeer = true
  assert !transport.owns conn packet
  conn.firstpeer = false
  assert transport.owns conn packet
  transport.input conn packet 2 0
  assert conn.result == quic.Lost && !conn.closing
}

-- A stream of the peer's can take the first slot before the prefix has
-- credit for a stream of its own.
fn peerfirst = {
  use std.quic
  let prefix = "prefix"
  quic.streams.clear conn.stream
  conn = quic.transport.State { result = quic.Ok, peersize = 12, probe = -1, idle = 30000000000, prefixid = -1, prefixsize = prefix.len }
  for i in 0..prefix.len { conn.prefix[i] = prefix[i] }
  conn.hs.verified = true
  conn.finishedsent = true
  let client = quic_tls.b32 APC
  let server = quic_tls.b32 APS
  var write = quic.crypto.traffic server
  quic.keys.install conn.hs.app server client
  quic.recovery.init conn.loss 1200
  conn.loss.confirmed = true
  quic.streams.init conn.stream
  quic.streams.configure conn.stream 65536 8192 8192 0
  assert (quic.transport.drive conn 1).len == 0 && conn.prefixid == -1
  -- STREAM id 1 offset 0 length 1 "x", then MAX_STREAMS 1.
  let packet = quic.packet.seal write quic.packet.Application false 0 conn.local "" "" (decode "0e010001781201") false
  quic.transport.input conn packet 2 1800000000
  assert conn.result == quic.Ok
  assert (quic.transport.drive conn 2).len > 0 && conn.prefixid > 0
  quic.streams.clear conn.stream
}

-- Memory for a connection and not for its first stream is AGAIN.
fn shortpool = {
  use std.quic
  quic.streams.clear conn.stream
  conn = quic.transport.State { }
  var entropy = arr 120 byte
  for i in 0..entropy.len { entropy[i] = byte (i + 1) }
  var cached = quic.handshake.Ticket { size = 32, received = 0, issued = 0, validuntil = 1000, authuntil = 1000, authdeadline = 1000000000000, early = true }
  cached.params.data = 65536
  cached.params.bidilocal = 65536
  cached.params.bidiremote = 65536
  cached.params.streams = 4
  var context = arr 96 byte
  var p = 0
  quic.tls.append context p (sha256 "localhost")
  quic.tls.append context p (sha256 "garden-x/1")
  quic.tls.append context p (sha256 "anchor")
  cached.scope = sha256 context
  let first = quic.transport.start conn "localhost" "garden-x/1" "anchor" entropy 1 10 cached "prefix"
  assert first == quic.Ok && conn.earlyactive
  quic.streams.clear conn.stream
  let need = quic.streams.RXDATA / quic.pool.PAGE + quic.streams.PEERS * quic.streams.STREAMPAGES
  let before = quic.pool.reserved
  let taken = quic.pool.PAGES - before - need - 2
  assert quic.pool.reserve taken
  assert quic.transport.start conn "localhost" "garden-x/1" "anchor" entropy 1 10 cached "prefix" == quic.Again
  quic.pool.unreserve taken
  assert quic.pool.reserved == before
}

-- RFC 9000 section 7.5. Receive the far end before the missing
-- first 4 KiB, independently of the size of the usual ServerHello.
fn initialwindow = {
  use std.quic.handshake std.quic.packet
  let s = ref cold
  s = handshake.State { }
  var data = arr 4096 byte
  for i in 0..data.len { data[i] = byte (i % 251) }
  assert handshake.feed s packet.Initial 4096 data "" 0 0
  assert s.iready == 0 && quic_crypto.same s.initial[4096..8192] data
  assert !handshake.feed s packet.Initial 8192 "x" "" 0 0
  assert s.error == std.quic.errors.CRYPTO_BUFFER_EXCEEDED
}

fn main = {
  clientcertificate ()
  initialwindow ()
  versionnegotiation ()
  hybrid ()
  hybridretry 20
  hybridretry 8
  ticketwindow ()
  fullticket ()
  agreement ()
  errors ()
  widths ()
  phaseorder ()
  usage ()
  validationprobe ()
  phases ()
  prefixcredit ()
  peerfirst ()
  shortpool ()
  firstopen ()
  parameters ()
  for mode in 0..12 { run mode }
  print "quic_handshake: independent TLS transcript, traffic secrets, refusals and delayed stream credit passed\n"
}
