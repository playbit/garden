-- Independent bytes in ap/testdata/v2.json. Account and peer IDs are
-- deliberately different; membership uses the account returned by SignedIn.
fn main = {
  use sys.ap.store std.ap
  var account = arr 16 byte
  var seed = arr 16 byte
  var sender = arr 16 byte
  var dest = arr 16 byte
  for i in 0..16 {
    account[i] = byte (16 + i)
    seed[i] = byte i
    sender[i] = byte (64 + i)
    dest[i] = byte (80 + i)
  }
  assert hex (store.pairheader 7 0x0102030405060708 seed account) "020000000000000007000000000000000807060504030201000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  let id = std.account.storeid account
  assert hex id "9eb9ccb2ddcfeee2375384956f89d555"
  let secret = std.quic.crypto.hmac seed (store.context id)
  assert hex secret "6291ec26ee0b5a740b2cf2ce56846cc1aff6707108316dc8bcfad6a99645aa05"
  let room = store.topic secret
  assert hex room "07eaa115e15fc2854834b61d01e41a9fb34bb5e3ceaae05b409b477184bd709c"
  var keys = ap.key ap.StoreEnvelope secret sender
  assert hex keys.cipher[0..32] "2abd0dcfee6d6499a08910bbba7285d79c88988dff031d79cd2802bd2a79a369"
  var body = arr 24 byte
  body[0] = 8
  body[4] = 6
  assert ap.crypto.seal keys 2 (ap.aad room sender dest 2 8) body
  assert hex body "06fcddcb95ad95bc7bc6a9160c7b64806f1197ab88a5cbb0"
  routes secret room account sender dest
  print "selected store derivations, membership, tag and frame bounds passed\n"
}

fn hex value str, expected str -> bool = {
  if value.len * 2 != expected.len then return false
  let digits = "0123456789abcdef"
  for i in 0..value.len {
    if digits[int value[i] / 16] != expected[2 * i] || digits[int value[i] % 16] != expected[2 * i + 1] then return false
  }
  true
}

fn routes secret arr 32 byte, room arr 32 byte, account arr 16 byte, sender arr 16 byte, dest arr 16 byte = {
  use std.ap sys.ap.store
  let zero = arr 16 byte
  var state = ap.Session { id = dest, account = account, root = secret, envelope = ap.StoreEnvelope, room = room }
  var outsider = sender
  outsider[0] = 255
  state.peers[0] = ap.Member { peer = outsider, account = outsider }
  assert ap.equal (store.peer state) zero
  var offered = 0
  let wire = packet secret room outsider dest 8
  assert opened state outsider wire false { f =>
    offered = offered + 1
    f.size == 8
  }
  assert offered == 0
  state.peers[1] = ap.Member { peer = sender, account = account }
  assert ap.equal (store.peer state) sender
  var third = arr 16 byte
  third[15] = 1
  state.peers[2] = ap.Member { peer = third, account = account }
  assert ap.equal (store.peer state) zero
  state.peers[2] = ap.Member { }
  let large = packet secret room sender dest store.FRAME_MAX
  assert opened state sender large false { f =>
    var tail = arr 1 byte
    offered = offered + 1
    int f.size == store.FRAME_MAX && memread f.memory (int f.size - 1) tail && tail[0] == byte ((int f.size - 1) % 251)
  }
  assert offered == 1
  state.peers[1].seq = 0
  assert !opened state sender large true { f =>
    offered = int f.size
    panic "unverified store frame"
  }
  assert state.peers[1].seq == 0
  state.peers[1] = ap.Member { }
  state.peers[2] = ap.Member { peer = third, account = account }
  assert opened state sender large false { f =>
    offered = int f.size
    panic "departed peer delivered"
  }
}

fn packet secret arr 32 byte, room arr 32 byte, sender arr 16 byte, dest arr 16 byte, size int -> arr byte = {
  var state = std.ap.Session { id = sender, root = secret, room = room, envelope = std.ap.StoreEnvelope }
  var bytes = buffer byte
  let header = encode (u32 size)
  assert std.ap.sendstream state dest size { part =>
    for b in part { push bytes b }
    true
  } { pos chunk =>
    for i in 0..chunk.len {
      let k = pos + i
      chunk[i] = if k < 4 then header[k] else byte (k % 251)
    }
    true
  }
  copy bytes[0..bytes.len]
}

fn opened state ref std.ap.Session, sender arr 16 byte, bytes arr byte, corrupt bool, deliver (fn sys.ap.store.Frame -> bool) -> bool = {
  use sys.ap.store std.ap
  var wire = bytes
  if corrupt then wire[wire.len - 1] = wire[wire.len - 1] ^ 1
  let get, reads = channel arr byte
  let put, input = channel arr byte
  var stream = std.quic.Stream { get, input }
  let writer = go apvector.supply reads put sender wire
  var r = ap.Reader { }
  let n, op = ap.prefix r stream
  assert op == ap.MESSAGE
  let accepted = store.receive state r stream n sys.ap.epoch (store.peer state) { f => deliver f }
  assert try await writer
  accepted
}
