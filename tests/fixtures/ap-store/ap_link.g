-- Disposable profiles only. Ping and Pong see ordinary byte Channels.
fn ping ready rchan wchan sys.link.Offer int std.scene.Msg, restored rchan bool, count int = {
  let offers = try recv ready
  let tx, requests = channel std.scene.Msg 4
  let grant, rx = sys.link.request 41 requests
  try send offers grant
  let first = try recv rx.data
  assert try decode int first == 42
  var buf = arr 4000 byte
  for i in 0..4000 { buf[i] = byte (i % 251) }
  for n in 0..4 {
    let size = if n == 0 then 0 else 3951 + n
    try send tx (copy buf[0..size])
    let echo = try recv rx.data
    assert std.ap.equal echo buf[0..size]
  }
  var latency = arr 100 int
  let start = monotime ()
  for i in 0..100 {
    let before = monotime ()
    try send tx (encode i)
    let reply = try recv rx.data
    assert try decode int reply == i + 1
    latency[i] = int ((monotime () - before) / 1us)
  }
  let usper = int ((monotime () - start) / 1us) / 100
  let bulk = monotime ()
  for i in 0..count {
    store buf 0 i
    try send tx (copy buf[0..4000])
  }
  let verified = try recv rx.data
  assert try decode int verified == count
  let micros = int ((monotime () - bulk) / 1us)
  for i in 1..latency.len {
    let sample = latency[i]
    var j = i
    while j > 0 && latency[j - 1] > sample {
      latency[j] = latency[j - 1]
      j = j - 1
    }
    latency[j] = sample
  }
  print "AP link RTT " usper " us, " (count * 4000) " bytes in " micros " us, p50/p95/p99 " latency[49] "/" latency[94] "/" latency[98] " us\n"
  var seq = 100
  loop {
    if !send tx (encode seq) then break
    if let answer = recv rx.data then {
      assert try decode int answer == seq + 1
      seq = seq + 1
      if seq % 20 == 0 then print "AP link ordered " seq "\n"
      std.time.sleep 10ms
    } else break
  }
  assert !send tx (copy "")
  assert !send offers sys.link.Offer { }
  for _ in rx.data { panic "unexpected reply" }
  print "AP link near closed " (walltime ()) "\n"
  let _ = try recv restored
  assert !send tx (copy "")
  assert !send offers sys.link.Offer { }
  if let _ = recv rx.data then panic "reply after expiry"
  print "AP link still closed\n"
}

fn pong grants sys.link.Reader (sys.link.Delivery int std.scene.Msg), count int = {
  var m = try recv grants.data
  let reply = m.tx
  let tx = try reply
  let rx = sys.link.reader m
  try send tx (encode (m.value + 1))
  for _ in 0..4 { try send tx (try recv rx.data) }
  for i in 0..100 {
    let request = try recv rx.data
    assert try decode int request == i
    try send tx (encode (i + 1))
  }
  for i in 0..count {
    let data = try recv rx.data
    assert data.len == 4000 && load int data 0 == i
    for j in 8..4000 { assert data[j] == byte (j % 251) }
  }
  try send tx (encode count)
  var seq = 100
  for request in rx.data {
    assert try decode int request == seq
    seq = seq + 1
    if !send tx (encode seq) then break
  }
  assert !send tx (copy "")
  for _ in grants.data { panic "duplicate grant" }
  print "AP link far closed " (walltime ()) "\n"
}

-- Even with the test's rendezvous secret, a second account may neither
-- supply a Hello nor receive a directed frame on Alice's link.
fn outsider name arr 32 byte = {
  use std.ap sys.ap.channel
  var s = try sys.ap.link.openstream ()
  var r = ap.Reader { }
  var state = ap.Session { envelope = ap.LinkEnvelope }
  var seed = arr 16 byte
  var id = arr 16 byte
  for i in 0..16 {
    seed[i] = byte i
    id[i] = byte (16 + i)
  }
  state.root = std.quic.crypto.hmac seed (channel.context id name)
  state.room = channel.topic state.root
  assert ap.writeframe s ap.JOIN state.room && ap.snapshot r s state
  var h = channel.Hello { }
  assert randombytes h.nonce
  for member in state.peers {
    if ap.equal member.account id then assert sys.ap.transmit state s sys.ap.epoch member.peer (encode h)
  }
  loop {
    let n, op = ap.prefix r s
    assert op != ap.MESSAGE
    let f = ap.control r s n op
    assert f.len != 0
    if op == ap.PRESENCE then {
      assert ap.presence state f
      if f[65] == 1 then assert sys.ap.transmit state s sys.ap.epoch f[33..49] (encode h)
    } else if op == ap.ACCEPTED then print "AP link outsider sent Hello\n" else assert false
  }
}

fn main = {
  use sys.ap std.vault
  let _, channelin = endpoint ap.Boot
  var boot = try recv channelin
  var compartment = try recv channelin
  let service = boot.service
  let records = boot.profile
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var q = std.quic.Service { try service }
  var v = vault.link (try tovault) (try fromvault)
  let profiles = try records
  var record = try recv profiles
  while record.len == 0 { record = try recv profiles }
  var enrollment = ap.Enrollment { }
  ap.active = try ap.profile record enrollment
  let owner = ap.link.start q v
  let done = ap.provision (vault.share v) enrollment false
  assert done.status == vault.Ok && ap.active.enrolled
  ap.serving = true
  let name = sha256 "garden.fixture.ping.v1"
  let role = try recv profiles
  if role[1] == 3 then outsider name
  let ready, started = channel wchan (sys.link.Offer int std.scene.Msg) 1
  let out, inbox = channel (sys.link.Delivery int std.scene.Msg) 1
  let held, gone = channel bool
  let near = role[1] == 1
  let resume, restored = channel bool 1
  var count = 64
  if role.len == 3 then {
    assert role[2] == 1 || role[2] == 2
    count = if role[2] == 1 then 512 else 8192
  }
  let client = if near then try spawn cell ping started restored count else try spawn cell pong sys.link.Reader { inbox, held } count
  let port = if near then sys.link.Port { ready = Some ready } else sys.link.Port { output = Some out, gone = Some gone }
  let path = spawn coro ap.channel.serve (vault.share v) name port
  if near then {
    let _ = try recv profiles
    try send resume true
    let notify, waiting = channel wchan (sys.link.Offer int std.scene.Msg) 1
    let idle = spawn coro ap.channel.serve (vault.share v) (sha256 "garden.fixture.idle") { ready = Some notify }
    let cancel = try recv profiles
    assert cancel[1] == 5
    drop idle
    if let _ = recv waiting then panic "unexpected peer"
    print "AP link canceled\n"
  }
  let _ = recv profiles
  drop path
  drop client
  drop owner
}
