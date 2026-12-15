-- Independent bytes in ap/testdata/v3.json. Account and peer IDs are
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
  confirmaccount account
  retryselection ()
  assert wake ()
  recovered ()
  unresolved false
  unresolved true
  for cut in 0..3 { deferred cut }
  print "selected store derivations, membership, tag and frame bounds passed\n"
}

-- Both sides are ready. A pending receipt must exclude KVR. On the
-- next read, Interrupt races a reply that already contains bytes.
fn wake -> bool = {
  use sys.ap.store std.quic std.mailbox
  let local, reader = channel mailbox.Packet 1
  store.binding.output = Some reader
  var packet = mailbox.Packet { size = 8 }
  packet.bytes[0] = 8
  assert send local packet
  let tx, requests = channel arr byte 3
  let replies, rx = channel arr byte 2
  var s = quic.Stream { tx, rx }
  var r = std.ap.Reader { }
  var pair = store.Round { pending = 1 }
  assert send replies (encode quic.Header { quic.WaitRead, quic.Again })
  var data = arr 9 byte
  store data 0 quic.Header { quic.WaitRead, quic.Ok }
  data[8] = 42
  assert send replies (copy data[0..9])
  let waiting, empty = store.waitinput s r pair
  assert waiting == quic.Again && empty == 0
  if pair.queued then panic "read ahead of receipt"
  pair.pending = 0
  let status, n = store.waitinput s r pair
  assert status == quic.Ok && n == 1 && r.pending[0] == 42
  drop s
  let ok, frame = store.next store.binding pair
  assert ok && (try frame).size == 8
  if pair.queued then panic "duplicate local frame"
  for i in 0..3 {
    let h = try decode quic.Header (try recv requests)
    assert h.op == (if i == 2 then quic.Interrupt else quic.WaitRead)
  }
  store.binding.output = None
  true
}

-- The anchor fits CONNECT but leaves no room for CONNECT_OPEN. Change
-- accounts during each of the two provider waits preceding the deferred write.
fn deferred cut int = {
  use sys.ap std.quic
  var p = ap.Profile { namesize = 1, casize = 3930, port = 443 }
  p.name[0] = 104
  p.token[0] = 91
  let out, requests = channel quic.Request
  var q = quic.Service { out }
  let job = spawn coro deferredpeer requests cut
  let c, s = ap.openrelay p q
  if let _ = c then assert cut == 0 else assert cut != 0
  if let _ = s then assert cut == 0 else assert cut != 0
  assert try await job
}

fn deferredpeer requests rchan std.quic.Request, cut int -> bool = {
  use std.quic
  let q = try recv requests
  assert q.head.op == quic.Connect && q.casize == 3930
  let commands, opens = channel arr byte
  let replies, offers = channel quic.StreamOffer
  if cut == 1 then {
    sys.ap.account.fence 0 (arr 16 byte)
    sys.ap.store.settled ()
  }
  assert send q.reply (quic.ConnOffer { head = quic.Header { op = quic.Connect }, out = Some commands, inbox = Some offers })
  if cut == 1 then {
    if let _ = recv opens then return false
    return true
  }
  let command = try recv opens
  assert std.ap.equal command (encode quic.Header { op = quic.Open })
  let writer, writes = channel arr byte
  let ack, results = channel arr byte
  if cut == 2 then {
    sys.ap.account.fence 0 (arr 16 byte)
    sys.ap.store.settled ()
  }
  assert send replies (quic.StreamOffer { head = quic.Header { op = quic.Open }, out = Some writer, inbox = Some results })
  if cut == 2 then {
    if let _ = recv writes then return false
    return true
  }
  let frame = try recv writes
  assert frame.len == 49 && frame[12] == std.ap.RESUME && frame[17] == 91
  send ack (encode quic.Header { op = quic.Write })
}

-- A signed-out Home confirms its first identity live. A refused second
-- confirmation must keep the owner's original selection available.
fn confirmaccount id arr 16 byte = {
  use sys.ap.store sys.ap
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  var link = std.vault.link tx rx
  let service = spawn coro vaultputs requests replies
  var candidate = ap.account.Candidate { profile = ap.Profile { account = id, slot = 1 } }
  let offered = std.account.Selection { 1, std.account.storeid id }
  var early = offered
  assert store.choose early
  assert !store.matches store.wanted ap.epoch ap.active
  assert ap.account.confirm link candidate true
  assert ap.active.generation == 1
  store.attempt = store.revision
  assert store.matches store.wanted ap.epoch ap.active
  candidate.profile.account[0] = 255
  var successor = std.account.Selection { 2, std.account.storeid candidate.profile.account }
  assert store.choose successor
  store.attempt = store.revision
  assert !store.matches store.wanted ap.epoch ap.active
  assert !ap.account.confirm link candidate true
  store.attempt = store.revision
  assert ap.active.generation == 1 && store.matches store.wanted ap.epoch ap.active
  assert store.choose early
  assert try await service
}

fn vaultputs input rchan arr byte, replies wchan arr byte -> bool = {
  for i in 0..3 {
    use std.vault
    let req = try decode vault.Request (try recv input)
    assert req.op == (if i == 1 then vault.SelectAccount else vault.Confirm)
    let answer = vault.Reply { serial = req.serial, status = (if i == 2 then vault.Invalid else vault.Ok) }
    assert send replies (encode answer)
  }
  true
}

fn recovered = {
  use sys.ap std.vault
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  var link = vault.link tx rx
  var c = ap.account.Candidate { profile = ap.Profile { slot = 2 } }
  c.profile.account[0] = 53
  assert ap.account.claim 2
  let work = spawn coro journalreply requests replies (ap.account.identity c.profile)
  assert ap.account.confirm link c true
  ap.account.release link 2
  assert ap.active.enrolled && ap.active.slot == 2 && ap.active.account[0] == 53
  assert ap.store.retrygeneration == ap.active.generation
  assert try await work
}

fn journalreply input rchan arr byte, replies wchan arr byte, identity arr byte -> bool = {
  use std.vault
  for i in 0..5 {
    let req = try decode vault.Request (try recv input)
    var answer = vault.Reply { serial = req.serial, status = vault.Full }
    if i == 0 then assert req.op == vault.Confirm else if i == 1 then {
      assert req.op == vault.Get
      answer.status = vault.Ok
      for b in identity { push answer.data b }
    } else if i == 2 then assert req.op == vault.SelectAccount else {
      assert req.op == vault.ForgetUnused
      answer.status = vault.Absent
    }
    assert send replies (encode answer)
  }
  true
}

-- A durable transition and its immediate identity read can both return
-- Full. The source epoch and the cached credential must already be fenced.
fn unresolved signout bool = {
  use sys.ap std.vault
  ap.active.enrolled = true
  ap.active.slot = 1
  ap.active.token[0] = 17
  let before = ap.epoch
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  var link = vault.link tx rx
  let worker = spawn coro refuse requests replies signout before
  var c = ap.account.Candidate { profile = ap.Profile { slot = 2 } }
  let ok = if signout then ap.account.signout link else ap.account.confirm link c true
  assert !ok && !ap.active.enrolled && ap.active.slot == 0 && ap.active.token[0] == 0
  if !signout then ap.account.release link 2
  assert try await worker
}

fn refuse requests rchan arr byte, replies wchan arr byte, signout bool, before int -> bool = {
  use sys.ap std.vault
  let first = try decode vault.Request (try recv requests)
  assert first.op == (if signout then vault.SignOut else vault.Confirm)
  assert ap.epoch > before && ap.active.token[0] == 0 && ap.store.changing != 0
  if signout then {
    let deadline = monotime () + 3sec
    while monotime () < deadline { yield () }
  }
  assert send replies (encode vault.Reply { serial = first.serial, status = vault.Full })
  let read = try decode vault.Request (try recv requests)
  assert read.op == vault.Get
  assert send replies (encode vault.Reply { serial = read.serial, status = vault.Full })
  if !signout then {
    for i in 0..2 {
      let cleanup = try decode vault.Request (try recv requests)
      assert cleanup.op == vault.ForgetUnused && std.ap.equal cleanup.name (if i == 0 then std.account.keyname 2 else std.account.signername 2)
      assert send replies (encode vault.Reply { serial = cleanup.serial, status = vault.Exists })
    }
  }
  true
}

-- A committed identity whose child is temporarily full publishes again on
-- the worker's retry clock, without a profile, grant or network change.
fn retryselection = {
  use sys.ap.store std.vault std.quic
  store.withdraw ()
  let tx, requests = channel arr byte
  let replies, rx = channel arr byte
  var link = vault.link tx rx
  let status = spawn coro selections requests replies
  sys.ap.account.selectaccount link
  assert store.retrygeneration == sys.ap.active.generation
  let timer, arms = channel arr byte 1
  let ticks, expired = channel quic.StreamOffer 1
  let owner, input = channel arr byte
  let control, frames = channel arr byte
  let worker = spawn coro store.serve quic.RetryClock { timer, expired } link input control
  let delay = try recv arms
  assert load u32 delay 0 == 100
  assert send ticks quic.StreamOffer { head = quic.Header { quic.WaitRetry, quic.Ok } }
  assert try await status
  drop owner
  let _ = try await worker
  assert store.retrygeneration == 0
  drop frames
}

fn selections input rchan arr byte, replies wchan arr byte -> bool = {
  use std.vault
  for i in 0..3 {
    let req = try decode vault.Request (try recv input)
    assert req.op == vault.SelectAccount && load u64 req.info 0 == sys.ap.active.generation
    assert send replies (encode vault.Reply { serial = req.serial, status = (if i == 2 then vault.Ok else vault.Full) })
  }
  true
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
  let empty = packet secret room outsider dest 0
  assert opened state outsider empty false { f =>
    offered = int f.size
    panic "empty off-account message delivered"
  }
  assert offered == 0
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
  let writer = spawn coro ap_vector.supply reads put sender wire
  var r = ap.Reader { }
  let n, op = ap.prefix r stream
  assert op == ap.MESSAGE
  let accepted = store.receive state r stream n sys.ap.epoch (store.peer state) { f => deliver f }
  assert try await writer
  accepted
}
