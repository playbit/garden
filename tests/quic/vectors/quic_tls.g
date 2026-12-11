-- RFC 8448 section 3 handshake- and application-level secrets.
fn b32 s str -> arr 32 byte = {
  var b = arr 32 byte
  quic_crypto.unhex s b
  b
}

-- A new CID's reset token is eligible only after sending to it. A
-- repeated announcement may retire the currently used one.
fn connectionids = {
  var s = std.quic.transport.State { peersize = 1, firstpeer = true, senttopeer = true }
  s.peer[0] = 1
  s.hs.params.hastoken = true
  s.cids[0].valid = true
  s.cids[0].size = 1
  s.cids[0].bytes[0] = 1
  s.cids[0].token[0] = 12
  var reset = arr 21 byte
  reset[0] = 64
  reset[5] = 12
  assert std.quic.transport.stateless s reset
  var newid = arr 20 byte
  newid[0] = 1
  newid[2] = 1
  newid[3] = 2
  newid[4] = 24
  var pos = 0
  assert std.quic.transport.newcid s newid pos == 0
  reset[5] = 24
  assert !std.quic.transport.stateless s reset
  newid[1] = 1
  pos = 0
  assert std.quic.transport.newcid s newid pos == 0
  assert s.peer[0] == 2 && s.currentseq == 1 && !std.quic.transport.stateless s reset
  s.senttopeer = true
  assert std.quic.transport.stateless s reset
  reset[5] = 12
  assert !std.quic.transport.stateless s reset
  std.quic.recovery.init s.loss 1200
  s.lastrecv = 42
  s.idle = 1000000
  s.result = std.quic.Ok
  assert std.quic.transport.wake s == 42 + 3 * std.quic.recovery.pto s.loss false
}

fn main = {
  connectionids ()
  let shared = b32 "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d"
  let hello = b32 "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8"
  let s = std.quic.tls.derive shared hello (arr 32 byte)
  assert quic_crypto.same s.handshake (b32 "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac")
  assert quic_crypto.same s.client (b32 "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21")
  assert quic_crypto.same s.server (b32 "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38")
  let app = std.quic.tls.application s.handshake (b32 "9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13")
  assert quic_crypto.same app.handshake (b32 "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919")
  assert quic_crypto.same app.client (b32 "9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5")
  assert std.quic.packet.reconstruct 0xa82f30eb 0x9b32 2 == 0xa82f9b32
  var lengths = arr 8 byte
  var pos = 0
  std.quic.packet.put lengths pos 0x3fffffffffffffff
  pos = 0
  assert std.quic.packet.number lengths pos == 0x3fffffffffffffff
  pos = 0
  assert std.quic.packet.number lengths[0..7] pos == -1
  var original = arr 8 byte
  var retry = arr 36 byte
  quic_crypto.unhex "8394c8f03e515708" original
  quic_crypto.unhex "ff000000010008f067a5502a4262b5746f6b656e04a265ba2eff4d829058fb3f0f2496ba" retry
  assert std.quic.retry.valid retry original
  retry[16] = retry[16] ^ 1
  assert !std.quic.retry.valid retry original
  print "quic_tls: RFC 8448 key schedule and QUIC packet numbers passed\n"
}
