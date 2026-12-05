-- Captured from independent Go crypto/tls QUICServer sessions using the
-- cold handshake in quichandshake. Go verified each client Finished.
const NST str = "0400008300093a802b6f333a00006ee32c5fc2410e7e4648e068c26faf45570b3ef90c27efa85fcce32b8d4be47d6c50768d00ea1160773dca992b9c7d65f23f9eefcb8383b8319c707089a982bab6ca29ec2cfb73997bdb2e452811b1c7ad30d00af8474e127ddefd9610190ecf533a980e39ba36fc281538610fca040008002a0004ffffffff"

const TICKETPSK str = "e4e0a6cb55fcfe0d207f8b6022b3db8732e9d228ebe266a3f0814add03a4add5"
const RCLIENT str = "010001870303000000000000000000000000000000000000000000000000000000000000000000000213010100015c0000000e000c0000096c6f63616c686f7374000a00060004001d0017000d00060004040308070010000700050474657374002b00030203040033006b0069001d00208520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a00170041046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f50039000a0f086162636465666768002d00020101002a0000002900990074006ee32c5fc2410e7e4648e068c26faf45570b3ef90c27efa85fcce32b8d4be47d6c50768d00ea1160773dca992b9c7d65f23f9eefcb8383b8319c707089a982bab6ca29ec2cfb73997bdb2e452811b1c7ad30d00af8474e127ddefd9610190ecf533a980e39ba36fc281538610fca042b6f333a002120a6d2d3c948282c9b0a9d12f0866c3f0360b92a3c59869f7c543ed164fff60cdc"
const REARLY str = "b0d15bcb5e6f76b3c2dfae254023b5f49d7810b9c4fc80f691dda8d30e9479f5"
const RSERVER str = "0200005c0303e2cdfa654a11786e917359aa5b8b9655f1ae227f2e65e350a3d804342ef5deec001301000034002b0002030400330024001d0020700fbd004c2a474a3f8725bb6b89642313e1f7c30925c8b8f07f27cedc1a504d002900020000"
const RFLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102002a0000140000204ea3bad6493bb377f28f55c26fa0a2276b1d4cc40c4e1c4a9e2269df9bcf5402"
const RHSC str = "d1dc266e585aea66623d2531ae8e604c0aeec2041f78386572de56bec05fda92"
const RHSS str = "cc1ec83fc15c20f0ae8868218a9b9ae219b3c7add48a0340c6ad6461d8ae331a"
const RFINISHED str = "140000200020d59e2ddea4b321ab26a8400afa23a8016faedd078979fd249fe8d202970e"
const RAPC str = "51c6dc91c861c9405f195ffa165ec0ece971b0fe7b5bbb1edadcc58423d27d45"
const RAPS str = "0a5ff5c2a5416f2dc15f34fd23b3597b7219ca3fd2902fcc9c2d7dca270f8635"
const NSERVER str = "0200005c030311c1f36b69819bbddea735aaecae532c1f8cb8178bdaa3128ce99bce28630d74001301000034002b0002030400330024001d00201238d333e38fc147bd2bdfd2c533b27022e58ffd4f75268ee61637aa2d399816002900020000"
const NFLIGHT str = "080000320030001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102140000207abb2b2d0db167ba72329fec63a948f1235b301c9c46d05562a2b22146710f77"
const NHSC str = "d52ae9c3157a2c28b86cd9fa15246f5394ef220b2af3f81b89ff642b5f9352e3"
const NHSS str = "98466672ee4b7b7ba1712dfa7d8cfba84f2cf6f6ba3bccce61f777ce45093871"
const NFINISHED str = "14000020aaafef54a9a518a86277b430e4643892ef82d3640ae0053676f740bfc8a5ddaf"
const NAPC str = "f9d78b3ccd5fce581bd69fe453af6bef70142b049087d9ab1b8707ef13af0e00"
const NAPS str = "de09261add640e949b21221d401b0a0575248716f985ead341082d5ba20ca280"
const DSERVER str = "020000560303e0545e6e44b7f8dac475e2b91439af5c69a86ff0672a7dd4daebbfc61f6691bb00130100002e002b0002030400330024001d00209a5d6ee56603132b12fd11f8d3affeccf9ed4d460d4c793fc9bfd54ac06bbf6f"
const DFLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102000000000b0000d4000000d00000cb3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b657003210017cb79fb2b4120f2b1ec65e4198d6e08b28e813feb01e4a400839b85e18080cea31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b6570034100b612c596e5777fc3fc9366532717800c158e160f77676b4e86d59bd359f56f91a1ba65307d988d0f9012c640d69e1f884b25dda476144f82b469feddfc2f030200000f000044080700408a076e454b6151d3d879237e1ab6076208ac45bfeb41813247a12033461f51e112413fb63ec23984e7e8c54af91727b8d4114d1049ca12f54e049f9d84b7850a14000020732a84165a8fae771696e5e70dd2037b6cf955b2ee1d86ea9ccb9818dcaf3601"
const DHSC str = "5283820db329d088966b5d30028e6a58721c14dc16655b7701615c368ec0abe7"
const DHSS str = "0c397105d1ff4ddcce2d768e8f4486aace42a5bb7cd2a66a8037b120bdcec1c3"
const DFINISHED str = "14000020307e88d26e765a0388e1cb3c88e7f1e45196ee311e456a2ab0469c3e8c8c339a"
const DAPC str = "c1441b12c8c24a1607bc0d45bda8d7c2ccb4c6480f07dedf6861a2f4e53b17fe"
const DAPS str = "246e66e61f9f7f5d32e026a9f64a8396d20805736089d26338060abc94197973"
const RNST str = "0400008300093a801660b26100006e74b9d12668ab5ea5c7ee1fb006b313a2d64bbfbdd94d944fc169b0517bacae95d9ad319e7ea705ed72870f714530e6eed96ef7387788b6220173117b3061cf28acc74e75fd3f05dd33af6bf9be893aa30976923237d397c671dbfc3a3697d620c0fba695acf38661d2584e631ffa0008002a0004ffffffff"
const RTICKETPSK str = "8a2f4c3a7244bc7fbed852d03470ff3cd6684fbc04869b937f74758bc8245a69"

-- Exercise each reconnect against the original session without nesting
-- their fixed CRYPTO reassembly buffers on the cell's native stack.
global reconnect std.quic.handshake.State

fn start s ref std.quic.handshake.State, cached ref std.quic.handshake.Ticket, name str, alpn str, anchor str, wall int, now int -> arr byte = {
  let scalar = quichandshake.decode "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
  var pscalar = arr 32 byte
  pscalar[31] = 1
  std.quic.handshake.begin s (arr 32 byte) scalar pscalar name alpn anchor (quichandshake.decode "0f086162636465666768") "12345678" cached wall now true
}

fn resumed cached ref std.quic.handshake.Ticket, mode int, wall int = {
  let s = ref reconnect
  let ca = quichandshake.decode quichandshake.CA
  let client = start s cached "localhost" "test" ca wall cached.received
  assert s.earlyoffered && quiccrypto.same client (quichandshake.decode RCLIENT)
  assert quichandshake.keys s.earlywrite REARLY
  let server = if mode == 0 then RSERVER else if mode == 1 then NSERVER else DSERVER
  assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quichandshake.decode server) "ABCDEFGH" wall 0
  assert s.hsready && s.resumed == (mode != 2)
  assert quichandshake.keys s.hswrite (if mode == 0 then RHSC else if mode == 1 then NHSC else DHSC)
  assert quichandshake.keys s.hsread (if mode == 0 then RHSS else if mode == 1 then NHSS else DHSS)
  let flight = if mode == 0 then RFLIGHT else if mode == 1 then NFLIGHT else DFLIGHT
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 (quichandshake.decode flight) "ABCDEFGH" wall 0
  assert s.verified && s.earlyaccepted == (mode == 0)
  assert quiccrypto.same s.clientflight[0..s.clientsize] (quichandshake.decode (if mode == 0 then RFINISHED else if mode == 1 then NFINISHED else DFINISHED))
  assert quichandshake.keys s.app.write (if mode == 0 then RAPC else if mode == 1 then NAPC else DAPC)
  assert quichandshake.keys s.app.read (if mode == 0 then RAPS else if mode == 1 then NAPS else DAPS)
  if mode == 0 then {
    assert std.quic.handshake.feed s std.quic.packet.Application 0 (quichandshake.decode RNST) "ABCDEFGH" (wall + 10) 10000000000
    assert quiccrypto.same s.newticket.psk (quichandshake.decode RTICKETPSK)
    assert s.newticket.authuntil == cached.authuntil && s.newticket.validuntil == cached.validuntil
  }
}

-- The last two bytes select identity zero from the single PSK offer.
fn run original ref std.quic.handshake.State, wall int = {
  original.params.idlems = 1000
  assert std.quic.handshake.message original std.quic.packet.Application (quichandshake.decode NST) "ABCDEFGH" wall 0
  var cached = original.newticket
  assert cached.size > 0 && cached.early && cached.validuntil == wall + 60
  assert cached.group == original.group && cached.group == 29
  assert cached.authuntil == cached.validuntil && cached.authdeadline == 60000000000
  assert cached.params.data == original.params.data
  assert !cached.params.hastoken && cached.params.idlems == 1000
  idletimer cached wall
  assert quiccrypto.same cached.psk (quichandshake.decode TICKETPSK)
  for mode in 0..3 { resumed cached mode wall }
  let ca = quichandshake.decode quichandshake.CA
  let s = ref reconnect
  for mode in 0..5 {
    let client = start s cached "localhost" "test" ca wall cached.received
    assert client.len > 0 && s.offered
    var server = quichandshake.decode RSERVER
    if mode == 0 then server[server.len - 1] = 1
    let accepted = std.quic.handshake.feed s std.quic.packet.Initial 0 server "ABCDEFGH" wall 0
    if mode == 0 then {
      assert !accepted && s.error == std.quic.errors.alert 47 && !s.verified
    } else {
      assert accepted && s.resumed
      var flight = quichandshake.decode RFLIGHT
      if mode == 1 then s.remembered.data = s.remembered.data + 1
      if mode == 2 then flight[flight.len - 1] = flight[flight.len - 1] ^ 1
      if mode == 3 then s.earlyoffered = false
      let epoch = if mode == 4 then cached.authuntil else wall
      assert !std.quic.handshake.feed s std.quic.packet.Handshake 0 flight "ABCDEFGH" epoch 0 && !s.verified
      if mode == 1 then assert s.error == std.quic.errors.PROTOCOL_VIOLATION
      if mode == 2 then assert s.failedverify && s.error == std.quic.errors.alert 51
      if mode == 3 then assert s.error == std.quic.errors.alert 110
      if mode == 4 then assert s.failedverify && s.error == std.quic.errors.alert 45
    }
  }
  for mode in 0..4 {
    let name = if mode == 0 then "elsewhere.test" else "localhost"
    let alpn = if mode == 1 then "other" else "test"
    let anchor = if mode == 2 then "different trust anchor" else ca[0..ca.len]
    let epoch = if mode == 3 then cached.validuntil else wall
    let client = start s cached name alpn anchor epoch cached.received
    assert client.len > 0 && !s.offered && !s.earlyoffered
  }
  pqcutover cached wall
  rollback (wall - 600)
}

-- Apply the previous timeout only when offering early data. The three-PTO
-- floor and handshake cap still apply, and the new handshake can raise it.
fn idletimer cached ref std.quic.handshake.Ticket, wall int = {
  let s = ref quichandshake.conn
  let ca = quichandshake.decode quichandshake.CA
  var entropy = arr 120 byte
  entropy[119] = 1
  for i in 0..2 {
    let epoch = if i == 0 then cached.validuntil else wall
    assert std.quic.transport.start s "localhost" "test" ca entropy 0 epoch cached "prefix" == std.quic.Ok
    assert s.hs.earlyoffered == (i == 1)
    if i == 0 then assert s.idle == 30000000000 && std.quic.transport.wake s == 5000000000
  }
  assert s.idle == 1000000000 && std.quic.transport.wake s == 3 * std.quic.recovery.pto s.loss false
  s.loss.smoothed = 10000000
  s.loss.variance = 1000000
  assert std.quic.transport.wake s == 1000000000
  s.lastrecv = 4500000000
  assert std.quic.transport.wake s == 5000000000
  s.hs.verified = true
  s.hs.earlyaccepted = true
  s.hs.params = cached.params
  s.hs.params.idlems = 0
  assert std.quic.transport.installed s && s.idle == 30000000000
}

-- The certificate has 660 seconds left. Ten minutes elapse on the
-- monotonic clock while the wall clock steps back during the reconnect.
fn rollback wall int = {
  let s = ref reconnect
  let ca = quichandshake.decode quichandshake.CA
  let first = 2000000000
  let deadline = first + 600000000000
  var empty = std.quic.handshake.Ticket { }
  let cold = start s empty "localhost" "test" ca wall first
  assert quiccrypto.same cold (quichandshake.decode quichandshake.CLIENT)
  assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quichandshake.decode quichandshake.SERVER) "ABCDEFGH" wall first
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 (quichandshake.decode quichandshake.FLIGHT) "ABCDEFGH" wall first
  assert s.verified && s.authuntil == wall + 600 && s.authdeadline == deadline
  assert std.quic.handshake.feed s std.quic.packet.Application 0 (quichandshake.decode NST) "ABCDEFGH" (wall + 1) (deadline - 10000000000)
  var cached = s.newticket
  assert cached.size > 0 && cached.authdeadline == deadline
  let flight = quichandshake.decode RFLIGHT
  let fin = flight.len - 36
  for i in 0..2 {
    let hello = start s cached "localhost" "test" ca (wall + 500) cached.received
    assert quiccrypto.same hello (quichandshake.decode RCLIENT)
    assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quichandshake.decode RSERVER) "ABCDEFGH" (wall + 500) cached.received
    assert std.quic.handshake.feed s std.quic.packet.Handshake 0 flight[0..fin] "ABCDEFGH" (wall + 501) (deadline - 2)
    let now = if i == 0 then deadline else deadline - 1
    let verified = std.quic.handshake.feed s std.quic.packet.Handshake fin flight[fin..flight.len] "ABCDEFGH" (wall + 2) now
    if i == 0 then {
      assert !verified && !s.verified && s.failedverify && s.error == std.quic.errors.alert 45
    } else assert verified && s.verified
  }
  let ticket = quichandshake.decode RNST
  assert std.quic.handshake.feed s std.quic.packet.Application 0 ticket "ABCDEFGH" (wall + 2) (deadline - 1)
  var renewed = s.newticket
  assert renewed.size > 0 && renewed.authdeadline == deadline && renewed.issued == wall + 2
  s.newticket = std.quic.handshake.Ticket { }
  assert std.quic.handshake.feed s std.quic.packet.Application ticket.len ticket "ABCDEFGH" (wall + 2) deadline
  assert s.newticket.size == 0
  for i in 0..2 {
    let hello = start s renewed "localhost" "test" ca (wall + 2) (deadline - 1 + i)
    assert hello.len > 0 && s.offered == (i == 0) && s.earlyoffered == (i == 0)
  }
}

-- Reuse a live classical ticket across a change of trust anchor. The outer
-- certificate fields come from an OpenSSL Ed25519-issued localhost leaf.
-- With explicit SPKI trust, CertificateVerify authenticates the pinned key.
fn pqcutover cached ref std.quic.handshake.Ticket, wall int = {
  use std.quic.handshake std.quic.x509 std.mldsa
  var spki = arr 1974 byte
  quiccrypto.unhex "308207b2300b0609608648016503040312038207a100" spki[0..22]
  let seed = arr 32 byte
  assert mldsa.publickey seed spki[22..spki.len]
  var leaf = buffer byte
  for b in quichandshake.decode "308208e030820892a003020102020101300506032b657030193117301506035504030c0e4669787475726520497373756572301e170d3236303130313030303030305a170d3331303130313030303030305a30143112301006035504030c096c6f63616c686f7374" { push leaf b }
  for b in spki { push leaf b }
  for b in quichandshake.decode "a37a307830140603551d11040d300b82096c6f63616c686f7374300b0603551d0f04040302078030130603551d25040c300a06082b06010505070301301d0603551d0e041604144e395ec606e6cce4d0dc2e2f071c509e0ab1d365301f0603551d2304183016801494e0eae3c3d18eb57ea0bed286d3c98552fd3373300506032b65700341004a4bfd5811cf3374d3e921573b97e97785e92c2ba663861db6647ccce4d8c126657254688ed2c551cce6050b997a5b970f30fe2ddafd4a715c4688c43f09850f" { push leaf b }
  var pin = buffer byte
  for b in x509.PIN_TAG { push pin b }
  for b in x509.fingerprint spki { push pin b }
  let s = ref reconnect
  let hello = start s cached "localhost" "test" pin wall cached.received
  assert hello.len > 0 && s.pqpin && !s.offered && !s.earlyoffered
  -- TLS Certificate with one leaf, empty request context and entry extensions.
  var cert = arr 4096 byte
  var pos = 0
  std.quic.tls.put cert pos 1 11
  std.quic.tls.put cert pos 3 (leaf.len + 9)
  std.quic.tls.put cert pos 1 0
  std.quic.tls.put cert pos 3 (leaf.len + 5)
  std.quic.tls.put cert pos 3 leaf.len
  std.quic.tls.append cert pos leaf
  std.quic.tls.put cert pos 2 0
  s.phase = 3
  assert handshake.message s std.quic.packet.Handshake cert[0..pos] "ABCDEFGH" wall cached.received
  assert s.key.scheme == x509.MLDSA65
  if x509.authenticate leaf pin "different.test" wall then panic "accepted a different DNS name"
  pin[8] = pin[8] ^ 1
  if x509.authenticate leaf pin "localhost" wall then panic "accepted a different public key"
  if x509.authenticate (quichandshake.decode quichandshake.CA) pin "localhost" wall then panic "accepted a classical leaf"

  var message = arr 130 byte
  for i in 0..64 { message[i] = 32 }
  let label = "TLS 1.3, server CertificateVerify"
  for i in 0..label.len { message[64 + i] = label[i] }
  let digest = sha256 s.transcript[0..s.used]
  for i in 0..32 { message[98 + i] = digest[i] }
  var body = arr 3313 byte
  quiccrypto.unhex "09050ced" body[0..4]
  assert mldsa.sign seed "" message (arr 32 byte) body[4..body.len]
  assert handshake.signature s body
  body[4] = body[4] ^ 1
  assert !handshake.signature s body && s.error == std.quic.errors.alert 51
}
