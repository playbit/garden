-- Captured from independent Go crypto/tls QUICServer sessions using the
-- cold handshake in quic_handshake. Go verified each client Finished.
-- tests/quic/peer/transcripts regenerates them with quic_handshake's.
const NST str = "0400008300093a80f8ab4a3100006e96889fc33340c162a8c6c7deef3667637b869f5f2d35737cd0ff39f5a954e2d58da96ea46d4f2ad981884c8284719dd74aba45d67fd6c4c73674defaf4dcfe006a0266fcd446a062ce6ac7fc252dc94fa07a9083faf6e0d9ca95000dcaa953992edfad51ede826824e785bab3cb00008002a0004ffffffff"

const TICKETPSK str = "4c368ca08f96dcba202e00c7a3f40cc96c5c6300828f0d997b07e15a160a6af5"
const RCLIENT str = "010001890303000000000000000000000000000000000000000000000000000000000000000000000213010100015e0000000e000c0000096c6f63616c686f7374000a00060004001d0017000d000800060403050308070010000700050474657374002b00030203040033006b0069001d00208520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a00170041046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f50039000a0f086162636465666768002d00020101002a0000002900990074006e96889fc33340c162a8c6c7deef3667637b869f5f2d35737cd0ff39f5a954e2d58da96ea46d4f2ad981884c8284719dd74aba45d67fd6c4c73674defaf4dcfe006a0266fcd446a062ce6ac7fc252dc94fa07a9083faf6e0d9ca95000dcaa953992edfad51ede826824e785bab3cb0f8ab4a3100212076439d305347ec825e61790e50509ce4f5bbdbcda6101e1f533a888d0f4b6a3b"
const REARLY str = "0f2d32c85d86435d688f0d0468bc4455007c2b74c2d3c0672780e4bc3c6208d4"
const RSERVER str = "0200005c03035d2bf291549c497ea1197ded14a89a92a67208976e4c5b7545e235af6c6e57f2001301000034002b0002030400330024001d002016830c03befc1b538792c29413f8ff3640838f86d0d3d9d36d5632233ea76237002900020000"
const RFLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102002a00001400002061347e2a6e200a6d93c620dead6c830eca4d41f3d0c814dd8916107a65248123"
const RHSC str = "35b0e5b6715cdc62d22ef969a9f5d6ac22c017580b907e46d94ae49b6dae781b"
const RHSS str = "e35f34f2d249bcb4a90b6961a1766ff9862719a2df7cf7be065303fe1ca74326"
const RFINISHED str = "14000020536a9b49359ad6b8674b94f82f2f26fe5ca7c84117a3a7f1c40e8f8aec3b75cf"
const RAPC str = "9edd81f66853fd0bc338744aac3434efbe3d0d1f9487d8ef134ba5ae5ab226c0"
const RAPS str = "67ac7b901b5c1ac228b78f6d31e2c2c0298230a16fc3d7102fb1ac663def6a4a"
const NSERVER str = "0200005c0303b2b1f6f410bbe08dde7cb3b6ee1d5e153c842a4ae72b5ae5ca3c8577eef26f32001301000034002b0002030400330024001d0020e872b9719fcc2343feafe9f7dbbd478fe0717de08aecd084c8352c8299a85552002900020000"
const NFLIGHT str = "080000320030001000070005047465737400390021000831323334353637380f0841424344454647480402412c05011006012008010214000020faf8430ca9154dea498cbe37caf01972bf0a790aed732757bf04221ccc2d0722"
const NHSC str = "7add96d01290e56db275eb874bb7160c81b7b37503e81fc5f446972b2c570805"
const NHSS str = "cf75f334073c056b2494c9d4644674cd5121282a8d8fe9d4d2fef303f22e1647"
const NFINISHED str = "1400002040274b9c7b02cd069b8a0a489798bc939b1c32f5e4ef3a407d8f70ab05d51ae3"
const NAPC str = "b0fbe554be3f9402eb0a7703fbd5b53568d8ef9b97c4cb968f46e85bc2574dcd"
const NAPS str = "0723775f2863e3fece18cf0cb326c861fc6f58dcbb5f1c89da6e8aceb0ebf334"
const DSERVER str = "02000056030399c127eb1f6c1146992a13e136753dc501556936609ca2521c85ec21b74215f200130100002e002b0002030400330024001d002097aa06069204d3306802ed007b66d31b3dacc1998ed7bd82a84319c3a095fe5b"
const DFLIGHT str = "080000360034001000070005047465737400390021000831323334353637380f0841424344454647480402412c050110060120080102000000000b0000d4000000d00000cb3081c8307ca003020102020101300506032b65703000301e170d3237303131353037303030305a170d3237303131353038303130305a3000302a300506032b65700321006507933522a61c4b645a853e2018bd2f37911af4a83c7b7ca1301d6530bcad43a31b301930170603551d110101ff040d300b82096c6f63616c686f7374300506032b65700341001d78d38aff771439812a8104445d715fa33fe2cb121f52d4c6b387c63547db4b37e5c9c33bf399137048c6b114ed077c04ec06c9f71d43ee1bb2e8d33450a50b00000f000044080700407bf2bbc725804f09b01ea2d7603597099eb98e9d0a9c63c3e7d7ba2bee3fc991bd4e06599106d2b0bfdbda8efd01c82ce6122a5a322d32c8f8f06cb25a0fd006140000209effe576b02ae19a9087c4296e2395f4db6ea649a9cc4f61f5e3d7aee9f4a54f"
const DHSC str = "7756b1d372eef3ec43c0fe166e63d3111b452cfa369b41afcacacfe004fab56d"
const DHSS str = "767b4346f5ecff7e5268ed41d36d312e338c7174b167d6dcc20f3b7c212c6ab9"
const DFINISHED str = "14000020860b3234211c7d276076c17f3f0e4c9433a42bd87aa5732c03f0a79bc383716b"
const DAPC str = "1fa6d71a13a87c6eee332c91119f176d2286cfdd2d30f33cc1c91c2d76f36383"
const DAPS str = "1f877d8cfb342c8b0d5021c488c06661639c881e804141f25ba71499f6d6aaa1"
const RNST str = "0400008300093a8092fc8fe300006efc4f1a47b0468430f90c33cad847638e17e6bef1e61e4eb0575a68de9a99a014a3de86399455100ee74d05e6791300e7db0fca2942d9409d02e4409c3ee8f40dca6099182ca7d10df68e1bf42240efc1629cc5f105b37f3494957ee34eebc83276f3e47b2d5cc7f503a0d52d53420008002a0004ffffffff"
const RTICKETPSK str = "dc09c8bec54cee4bc307ba0e9fd591d1f322007fbe34713bcda58840aa66f88d"

-- Exercise each reconnect against the original session without nesting
-- their fixed CRYPTO reassembly buffers on the cell's native stack.
global reconnect std.quic.handshake.State

fn start s ref std.quic.handshake.State, cached ref std.quic.handshake.Ticket, name str, alpn str, anchor str, wall int, now int -> arr byte = {
  let scalar = quic_handshake.decode "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
  var pscalar = arr 32 byte
  pscalar[31] = 1
  std.quic.handshake.begin s (arr 32 byte) scalar pscalar name alpn anchor (quic_handshake.decode "0f086162636465666768") "12345678" cached wall now true
}

fn resumed cached ref std.quic.handshake.Ticket, mode int, wall int = {
  let s = ref reconnect
  let ca = quic_handshake.decode quic_handshake.CA
  let client = start s cached "localhost" "test" ca wall cached.received
  assert s.earlyoffered && quic_crypto.same client (quic_handshake.decode RCLIENT)
  assert quic_handshake.keys s.earlywrite REARLY
  let server = if mode == 0 then RSERVER else if mode == 1 then NSERVER else DSERVER
  assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quic_handshake.decode server) "ABCDEFGH" wall 0
  assert s.hsready && s.resumed == (mode != 2)
  assert quic_handshake.keys s.hswrite (if mode == 0 then RHSC else if mode == 1 then NHSC else DHSC)
  assert quic_handshake.keys s.hsread (if mode == 0 then RHSS else if mode == 1 then NHSS else DHSS)
  let flight = if mode == 0 then RFLIGHT else if mode == 1 then NFLIGHT else DFLIGHT
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 (quic_handshake.decode flight) "ABCDEFGH" wall 0
  assert s.verified && s.earlyaccepted == (mode == 0)
  assert quic_crypto.same s.clientflight[0..s.clientsize] (quic_handshake.decode (if mode == 0 then RFINISHED else if mode == 1 then NFINISHED else DFINISHED))
  assert quic_handshake.keys s.app.write (if mode == 0 then RAPC else if mode == 1 then NAPC else DAPC)
  assert quic_handshake.keys s.app.read (if mode == 0 then RAPS else if mode == 1 then NAPS else DAPS)
  if mode == 0 then {
    assert std.quic.handshake.feed s std.quic.packet.Application 0 (quic_handshake.decode RNST) "ABCDEFGH" (wall + 10) 10000000000
    assert quic_crypto.same s.newticket.psk (quic_handshake.decode RTICKETPSK)
    assert s.newticket.authuntil == cached.authuntil && s.newticket.validuntil == cached.validuntil
  }
}

-- The last two bytes select identity zero from the single PSK offer.
fn run original ref std.quic.handshake.State, wall int = {
  original.params.idlems = 1000
  assert std.quic.handshake.message original std.quic.packet.Application (quic_handshake.decode NST) "ABCDEFGH" wall 0
  var cached = original.newticket
  assert cached.size > 0 && cached.early && cached.validuntil == wall + 60
  assert cached.group == original.group && cached.group == 29
  assert cached.authuntil == cached.validuntil && cached.authdeadline == 60000000000
  assert cached.params.data == original.params.data
  assert !cached.params.hastoken && cached.params.idlems == 1000
  idletimer cached wall
  assert quic_crypto.same cached.psk (quic_handshake.decode TICKETPSK)
  for mode in 0..3 { resumed cached mode wall }
  let ca = quic_handshake.decode quic_handshake.CA
  let s = ref reconnect
  for mode in 0..5 {
    let client = start s cached "localhost" "test" ca wall cached.received
    assert client.len > 0 && s.offered
    var server = quic_handshake.decode RSERVER
    if mode == 0 then server[server.len - 1] = 1
    let accepted = std.quic.handshake.feed s std.quic.packet.Initial 0 server "ABCDEFGH" wall 0
    if mode == 0 then {
      assert !accepted && s.error == std.quic.errors.alert 47 && !s.verified
    } else {
      assert accepted && s.resumed
      var flight = quic_handshake.decode RFLIGHT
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
  let s = ref quic_handshake.conn
  let ca = quic_handshake.decode quic_handshake.CA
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
  let ca = quic_handshake.decode quic_handshake.CA
  let first = 2000000000
  let deadline = first + 600000000000
  var empty = std.quic.handshake.Ticket { }
  let cold = start s empty "localhost" "test" ca wall first
  assert quic_crypto.same cold (quic_handshake.decode quic_handshake.CLIENT)
  assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quic_handshake.decode quic_handshake.SERVER) "ABCDEFGH" wall first
  assert std.quic.handshake.feed s std.quic.packet.Handshake 0 (quic_handshake.decode quic_handshake.FLIGHT) "ABCDEFGH" wall first
  assert s.verified && s.authuntil == wall + 600 && s.authdeadline == deadline
  assert std.quic.handshake.feed s std.quic.packet.Application 0 (quic_handshake.decode NST) "ABCDEFGH" (wall + 1) (deadline - 10000000000)
  var cached = s.newticket
  assert cached.size > 0 && cached.authdeadline == deadline
  let flight = quic_handshake.decode RFLIGHT
  let fin = flight.len - 36
  for i in 0..2 {
    let hello = start s cached "localhost" "test" ca (wall + 500) cached.received
    assert quic_crypto.same hello (quic_handshake.decode RCLIENT)
    assert std.quic.handshake.feed s std.quic.packet.Initial 0 (quic_handshake.decode RSERVER) "ABCDEFGH" (wall + 500) cached.received
    assert std.quic.handshake.feed s std.quic.packet.Handshake 0 flight[0..fin] "ABCDEFGH" (wall + 501) (deadline - 2)
    let now = if i == 0 then deadline else deadline - 1
    let verified = std.quic.handshake.feed s std.quic.packet.Handshake fin flight[fin..flight.len] "ABCDEFGH" (wall + 2) now
    if i == 0 then {
      assert !verified && !s.verified && s.failedverify && s.error == std.quic.errors.alert 45
    } else assert verified && s.verified
  }
  let ticket = quic_handshake.decode RNST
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
  quic_crypto.unhex "308207b2300b0609608648016503040312038207a100" spki[0..22]
  let seed = arr 32 byte
  assert mldsa.publickey seed spki[22..spki.len]
  var leaf = buffer byte
  for b in quic_handshake.decode "308208e030820892a003020102020101300506032b657030193117301506035504030c0e4669787475726520497373756572301e170d3236303130313030303030305a170d3331303130313030303030305a30143112301006035504030c096c6f63616c686f7374" { push leaf b }
  for b in spki { push leaf b }
  for b in quic_handshake.decode "a37a307830140603551d11040d300b82096c6f63616c686f7374300b0603551d0f04040302078030130603551d25040c300a06082b06010505070301301d0603551d0e041604144e395ec606e6cce4d0dc2e2f071c509e0ab1d365301f0603551d2304183016801494e0eae3c3d18eb57ea0bed286d3c98552fd3373300506032b65700341004a4bfd5811cf3374d3e921573b97e97785e92c2ba663861db6647ccce4d8c126657254688ed2c551cce6050b997a5b970f30fe2ddafd4a715c4688c43f09850f" { push leaf b }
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
  if x509.authenticate (quic_handshake.decode quic_handshake.CA) pin "localhost" wall then panic "accepted a classical leaf"

  var message = arr 130 byte
  for i in 0..64 { message[i] = 32 }
  let label = "TLS 1.3, server CertificateVerify"
  for i in 0..label.len { message[64 + i] = label[i] }
  let digest = sha256 s.transcript[0..s.used]
  for i in 0..32 { message[98 + i] = digest[i] }
  var body = arr 3313 byte
  quic_crypto.unhex "09050ced" body[0..4]
  assert mldsa.sign seed "" message (arr 32 byte) body[4..body.len]
  assert handshake.signature s body
  body[4] = body[4] ^ 1
  assert !handshake.signature s body && s.error == std.quic.errors.alert 51
}
