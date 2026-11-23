-- Full handshake from an independent Go crypto/tls QUICServer. Go
-- accepted the client Finished and emitted the traffic secrets below.
-- The certificate is public and its fixed test clock is epoch 1800000000.
const APC str = "b958ed80668d8704451a9e439292fd3dd4727a0e4f17e84082df4b10b98ae28e"

const APS str = "e850dc89e6fe1c217a2ad22403c50f0e8907fc091107a11406c700b76523ccde"
const CA str = "3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b657003210017cb79fb2b4120f2b1ec65e4198d6e08b28e813feb01e4a400839b85e18080cea31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b6570034100b612c596e5777fc3fc9366532717800c158e160f77676b4e86d59bd359f56f91a1ba65307d988d0f9012c640d69e1f884b25dda476144f82b469feddfc2f0302"
const CLIENT str = "010000e6030300000000000000000000000000000000000000000000000000000000000000000000021301010000bb0000000e000c0000096c6f63616c686f7374000a00060004001d0017000d00060004040308070010000700050474657374002b00030203040033006b0069001d00208520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a00170041046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f50039000a0f086162636465666768002d00020101"
const FINISHED str = "14000020d40dbac07bb13e0ea7a164834016f86effe422751da77ed68987657aab9819b6"
const FLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102000000000b0000d4000000d00000cb3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b657003210017cb79fb2b4120f2b1ec65e4198d6e08b28e813feb01e4a400839b85e18080cea31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b6570034100b612c596e5777fc3fc9366532717800c158e160f77676b4e86d59bd359f56f91a1ba65307d988d0f9012c640d69e1f884b25dda476144f82b469feddfc2f030200000f00004408070040aa8d16bd9ef4ba6e55f76845a4214e048df3a95bd6bb3432408ddd1ba5f67515e05daeb9f5a115485d4dd5ac7622decb530791a91058fd6ad70fe744312f6c011400002090c1970464c91ef673093557265ebd29f76dbeeae0060dc0562987d44bcdc285"
const HSC str = "80d9578db57f171bd188a2fe53be23c438a32f4671dde8c9ad7892edefd23361"
const HSS str = "00e99ef1d2edf3b558862987c2ca4cce3127f69e3e4ed1811cc8f48bab230396"
const SERVER str = "020000560303908128ea1f3292ce033a89747d81b11bf472dff7f51ee2a1e06b6fe5755c91e500130100002e002b0002030400330024001d00200546c2a4b138266ece36d5fdbdc6cc207048c259a31a388afacebdc56f78a640"

fn decode encoded str -> arr byte = {
  var out = copy encoded[0..encoded.len / 2]
  quiccrypto.unhex encoded out
  out
}

fn keys received ref std.quic.crypto.Keys, encoded str -> bool = {
  let want = std.quic.crypto.traffic (decode encoded)
  quiccrypto.same received.cipher want.cipher && quiccrypto.same received.iv want.iv && quiccrypto.same received.hp want.hp
}

-- A GREASE extension and the QUIC early_data sentinel on an authenticated
-- ticket keep the connection open. The next ticket carries a bad sentinel.
fn run mode int = {
  var s = std.quic.handshake.State { }
  let random = arr 32 byte
  let scalar = decode "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
  var ca = decode CA
  if mode == 3 then ca[ca.len - 1] = ca[ca.len - 1] ^ 1
  var pscalar = arr 32 byte
  pscalar[31] = 1
  var cached = std.quic.handshake.Ticket { }
  let hello = std.quic.handshake.begin s random scalar pscalar "localhost" "test" ca (decode "0f086162636465666768") "12345678" cached 1800000000 0 false
  assert quiccrypto.same hello (decode CLIENT)
  let server = decode SERVER
  var flight = decode FLIGHT
  let scid = "ABCDEFGH"
  let now = if mode == 7 then 1800007200 else 1800000000
  assert std.quic.handshake.feed s std.quic.packet.Initial 3 server[3..server.len] scid now 0
  assert !s.hsready
  assert std.quic.handshake.feed s std.quic.packet.Initial 0 server[0..15] scid now 0
  assert s.hsready && !s.verified
  assert keys s.hsread HSS && keys s.hswrite HSC
  if mode == 1 then flight[flight.len - 1] = flight[flight.len - 1] ^ 1
  if mode == 2 then flight[flight.len - 37] = flight[flight.len - 37] ^ 1
  if mode == 4 then flight[34] = flight[34] ^ 1
  if mode == 6 then flight[13] = flight[13] ^ 1
  assert std.quic.handshake.feed s std.quic.packet.Handshake 39 flight[39..flight.len] scid now 0
  if mode == 5 then flight[40] = flight[40] ^ 1
  let ok = std.quic.handshake.feed s std.quic.packet.Handshake 0 flight[0..45] scid now 0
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
  assert quiccrypto.same s.finished (decode FINISHED)
  assert keys s.app.read APS && keys s.app.write APC
  assert s.params.bidilocal == 16 && s.params.bidiremote == 32 && s.params.data == 300 && s.params.streams == 2
  assert s.params.maxackdelayms == 25 && s.params.ackdelayexponent == 3
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 flight scid now 0
  quicresumption.run s now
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
  var s = std.quic.handshake.State { verified = true }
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
  var s = std.quic.handshake.State { verified = true }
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
  var state = std.quic.handshake.State { }
  state.originalsize = 8
  for i in 0..8 { state.original[i] = byte 49 + byte i }
  let token = "000102030405060708090a0b0c0d0e0f"
  assert std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480210000102030405060708090a0b0c0d0e0f") "ABCDEFGH"
  assert state.params.hastoken && quiccrypto.same state.params.token (decode token)
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480200") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480f084142434445464748") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f084142434445464748030101") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647480a0115") "ABCDEFGH"
  assert !std.quic.handshake.transportparams state (decode "000831323334353637380f0841424344454647481000") "ABCDEFGH"
  var server = decode SERVER
  let hrr = decode "cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c"
  for i in 0..32 { server[6 + i] = hrr[i] }
  var alert = 0
  var resumed = false
  if let accepted = std.quic.tls.serverhello server[4..server.len] (arr 32 byte) (arr 32 byte) false resumed alert then assert false
  assert alert == 47
}

-- Protect with one endpoint's keys and parse with the other's. Packet
-- numbers cross two changes of phase, including out-of-order old data.
fn sendkey s ref std.quic.keys.State, n int -> arr byte = std.quic.packet.seal s.write std.quic.packet.Application s.phase n "CID" "" "" "abc" false

fn checkkey s ref std.quic.keys.State, frame str, expected int, now int -> bool = {
  var b = copy frame
  if let h = std.quic.packet.header b 3 then {
    var hdr = h
    if let o = std.quic.packet.application b hdr s expected now 10 8 then return quiccrypto.same b[o.offset..o.offset + o.length] "abc"
  }
  false
}

fn phases = {
  var client = std.quic.keys.State { }
  var server = std.quic.keys.State { }
  let a = quictls.b32 APC
  let b = quictls.b32 APS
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

global conn std.quic.transport.State

-- The peer opens stream credit after the handshake. The prefix has to
-- reach it even when the caller waits to claim stream 0 with OPEN.
fn prefixcredit = {
  let prefix = "prefix"
  conn = std.quic.transport.State { result = std.quic.Ok, peersize = 12, probe = -1, idle = 30000000000, prefixid = -1, prefixsize = prefix.len }
  for i in 0..prefix.len { conn.prefix[i] = prefix[i] }
  conn.hs.verified = true
  conn.finishedsent = true
  let client = quictls.b32 APC
  let server = quictls.b32 APS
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
      for i in 0..4 { assert std.quic.packet.number body p == 0 }
      assert std.quic.packet.number body p == 14
      assert std.quic.packet.number body p == 0
      assert std.quic.packet.number body p == 0
      assert std.quic.packet.number body p == prefix.len
      assert quiccrypto.same body[p..body.len] prefix
    } else assert false
  } else assert false
  let status, id = std.quic.transport.open conn
  assert status == std.quic.Ok && id == 0 && (std.quic.transport.drive conn 3).len == 0
}

-- Exercise the public binding with the opposite ordering. One CONNECT_OPEN
-- supplies the prefix and the same verified connection receives both OPENs.
fn firstopen = {
  let tx, rx = channel std.quic.Request
  let peer = go latecredit rx
  var service = std.quic.Service { tx }
  var scope = arr 32 byte
  scope[0] = 1
  let status, conn, stream = std.quic.connectopen service (arr 4 byte) 443 "localhost" "test" "ca" scope "prefix"
  assert status == std.quic.Ok
  let c = try conn
  let s = try stream
  assert try await peer
}

fn latecredit requests rchan std.quic.Request -> bool = {
  let q = try recv requests
  let end = int q.namesize + int q.alpnsize + int q.casize
  assert q.head.op == std.quic.ConnectOpen && q.body[end] == 6 && quiccrypto.same q.body[end + 34..end + 40] "prefix"
  let commands, opens = channel arr byte
  let replies, offers = channel std.quic.StreamOffer
  assert send q.reply (std.quic.ConnOffer { head = std.quic.Header { op = q.head.op }, out = Some commands, inbox = Some offers })
  for i in 0..2 {
    let request = try recv opens
    assert quiccrypto.same request (encode std.quic.Header { op = std.quic.Open })
    if i == 0 then {
      assert send replies (std.quic.StreamOffer { head = std.quic.Header { std.quic.Open, std.quic.Again } })
    } else {
      let out, rx = channel arr byte
      let tx, inbox = channel arr byte
      assert send replies (std.quic.StreamOffer { head = std.quic.Header { op = std.quic.Open }, out = Some out, inbox = Some inbox })
    }
  }
  true
}

-- Each case seals one peer packet, drives the service, opens the close
-- with independent read keys, and checks the exact wire code and frame.
fn wireclose level std.quic.packet.Level, hex str, expected int, frame int, verify bool = {
  conn = std.quic.transport.State { result = std.quic.Again, peersize = 12, probe = -1 }
  let client = quictls.b32 APC
  let server = quictls.b32 APS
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
  if let share = std.quic.p256dh.share k then { assert quiccrypto.same share pub } else assert false
  var shared = arr 32 byte
  assert std.quic.p256dh.agree k peer shared
  assert quiccrypto.same shared (decode "d6840f6b42f6edafd13116e0e12565202fef8e9ece7dce03812464d04b9442de")
  let n = decode "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551"
  assert !std.quic.p256dh.valid n && !std.quic.p256dh.valid (arr 32 byte)
  let last = decode "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632550"
  let negbase = decode "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296b01cbd1c01e58065711814b583f061e9d431cca994cea1313449bf97c840ae0a"
  if let share = std.quic.p256dh.share last then {
    assert quiccrypto.same share negbase
  } else assert false
  peer[64] = peer[64] ^ 1
  assert !std.quic.p256dh.agree k peer shared
  peer[0] = 2
  assert !std.quic.p256dh.agree k peer shared
}

fn main = {
  ticketwindow ()
  fullticket ()
  agreement ()
  errors ()
  phases ()
  prefixcredit ()
  firstopen ()
  parameters ()
  for mode in 0..8 { run mode }
  print "quichandshake: independent TLS transcript, traffic secrets, refusals and delayed stream credit passed\n"
}
