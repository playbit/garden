-- Transmit a maximum-size frame through a stream that reports backpressure
-- at four 64 KiB boundaries. Use the actual QUIC provider timer to park,
-- so every stall fits the limit while the complete transfer exceeds it.
fn main startup wchan std.quic.Request = {
  use sys.ap.store std.quic std.ap
  var local = arr 16 byte
  var remote = arr 16 byte
  local[0] = 1
  remote[0] = 2
  var state = ap.Session { id = local, envelope = ap.StoreEnvelope }
  state.peers[0] = ap.Member { peer = remote }
  assert parked state
  let tx, requests = channel arr byte
  let responses, rx = channel arr byte
  var stream = quic.Stream { tx, rx }
  var q = quic.Service { startup }
  let timer = try quic.retryclock q
  if let _ = quic.retryclock q then panic "clock already reserved"
  drop q
  let sink = spawn coro consume requests responses quic.RetryClock { clone timer.out, clone timer.inbox }
  let size = store.FRAME_MAX
  let memory = try memcreate ((size + 4095) / 4096 * 4096)
  assert memwrite memory 0 (encode (u32 size))
  var frame = store.Frame { u32 size, memory }
  let start = monotime ()
  assert store.transmitframe state stream sys.ap.epoch remote frame
  assert try await sink
  assert monotime () - start >= 12sec
  print "selected store maximum frame passed four backpressure waits\n"
  discard state timer
}

fn consume input rchan arr byte, output wchan arr byte, timer std.quic.RetryClock -> bool = {
  var clock = timer
  var accepted = 0
  var stalls = 0
  let total = sys.ap.store.FRAME_MAX + 77
  while accepted < total {
    use std.quic
    let wire = try recv input
    let h = try decode quic.Header wire[0..8]
    assert h.op == quic.Write && wire.len > 8
    var response = quic.Header { quic.Write, quic.Ok }
    if stalls < 4 && accepted >= 65536 * (stalls + 1) then {
      assert quic.retryafter clock 3000
      let reply = try recv clock.inbox
      assert reply.head.op == quic.WaitRetry && reply.head.status == quic.Ok
      response.status = quic.Again
      stalls = stalls + 1
    } else accepted = accepted + wire.len - 8
    assert send output (encode response)
  }
  accepted == total && stalls == 4
}

-- Leave the offered Pair in the control queue. Its attached endpoint stays
-- live while the byte reader in the fixture cell waits for teardown.
fn holdcontrol reader rchan arr byte, stop rchan bool = {
  let _ = recv stop
  drop reader
}

-- Buffer WaitRead so the worker parks in select before we fence it.
-- A canceled select still owns its registrations until a case fires.
fn parked state std.ap.Session -> bool = {
  use sys.ap.store std.quic
  let control, reader = channel arr byte 2
  let done, stop = channel bool
  let _ = try spawn cell holdcontrol reader stop
  store.binding.control = Some control
  let get, reads = channel arr byte 1
  let put, inbox = channel arr byte
  store.binding.worker = Some (spawn coro membership state (quic.Stream { get, inbox }))
  let request = try decode quic.Header (try recv reads)
  assert request.op == quic.WaitRead && store.binding.paired
  store.fence ()
  assert !store.binding.paired
  assert send put (encode quic.Header { quic.WaitRead, quic.Again })
  if let _ = recv reads then return false
  assert send done true
  store.settled ()
  store.attempt = store.revision
  print "selected store canceled an idle read before the QUIC reply\n"
  true
}

-- Fragment the first Message prefix and its encrypted body on an admitted
-- pair. Reaching the subsequent EOF proves the complete broadcast drained.
fn discard state ref std.ap.Session, timer std.quic.RetryClock = {
  use sys.ap.store std.ap
  var outsider = arr 16 byte
  outsider[0] = 3
  let wire = ap_store_vector.packet state.root state.room outsider (arr 16 byte) 8193
  var message = buffer byte
  for b in ap.header ap.MESSAGE (wire.len + 11) { push message b }
  for b in state.room { push message b }
  for b in outsider { push message b }
  for b in wire[37..wire.len] { push message b }
  let control, reader = channel arr byte 1
  let done, stop = channel bool
  let _ = try spawn cell holdcontrol reader stop
  store.binding.control = Some control
  let get, reads = channel arr byte
  let put, inbox = channel arr byte
  store.binding.worker = Some (spawn coro membership (copy state) (std.quic.Stream { get, inbox }))
  assert slowbody reads put (copy message[0..message.len]) timer
  assert !store.binding.paired
  assert send done true
  print "selected pair survived a slow unrelated broadcast and closed during the next one\n"
}

fn membership state std.ap.Session, stream std.quic.Stream -> int = {
  var member = state
  var s = stream
  var r = std.ap.Reader { }
  sys.ap.store.events member s r sys.ap.epoch 1
  0
}

fn slowbody reads rchan arr byte, put wchan arr byte, body arr byte, timer std.quic.RetryClock -> bool = {
  use std.quic
  var clock = timer
  var pos = 0
  while pos < body.len {
    let h = try decode quic.Header (try recv reads)
    assert h.op == quic.WaitRead
    if pos > 0 && pos < 5 || pos >= 77 && pos < 1101 then {
      assert quic.retryafter clock 3000
      let reply = try recv clock.inbox
      assert reply.head.op == quic.WaitRetry && reply.head.status == quic.Ok
    }
    let n = if pos < 5 then 1 else if pos == 5 then 72 else if pos < 1101 then 256 else if body.len - pos < 2048 then body.len - pos else 2048
    var reply = arr 2056 byte
    store reply 0 quic.Header { op = quic.WaitRead }
    for i in 0..n { reply[8 + i] = body[pos + i] }
    assert send put (copy reply[0..8 + n])
    pos = pos + n
  }
  let next = try decode quic.Header (try recv reads)
  assert next.op == quic.WaitRead && sys.ap.store.binding.paired
  var fragment = arr 136 byte
  store fragment 0 quic.Header { op = quic.WaitRead }
  for i in 0..128 { fragment[8 + i] = body[i] }
  assert send put (copy fragment[0..136])
  let waiting = try decode quic.Header (try recv reads)
  assert waiting.op == quic.WaitRead
  sys.ap.store.fence ()
  -- Canceling only this worker drops its stream and the pending WaitRead.
  if let _ = recv reads then return false
  true
}
