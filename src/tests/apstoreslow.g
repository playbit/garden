-- Transmit a maximum-size frame through a stream that reports backpressure
-- at four 64 KiB boundaries. Use the actual QUIC provider timer to park,
-- so every stall fits the limit while the complete transfer exceeds it.
fn main = {
  use sys.ap.store std.ap
  var local = arr 16 byte
  var remote = arr 16 byte
  local[0] = 1
  remote[0] = 2
  var state = ap.Session { id = local, envelope = ap.StoreEnvelope }
  state.peers[0] = ap.Member { peer = remote }
  let tx, requests = channel arr byte
  let responses, rx = channel arr byte
  var stream = std.quic.Stream { tx, rx }
  let sink = go consume requests responses (std.quic.service ())
  let size = store.FRAME_MAX
  let memory = try memcreate ((size + 4095) / 4096 * 4096)
  assert memwrite memory 0 (encode (u32 size))
  var frame = store.Frame { u32 size, memory }
  let start = monotime ()
  assert store.transmitframe state stream sys.ap.epoch remote frame
  assert try await sink
  assert monotime () - start >= 12sec
  print "selected store maximum frame passed four backpressure waits\n"
}

fn consume input rchan arr byte, output wchan arr byte, timer std.quic.Service -> bool = {
  var q = timer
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
      let alarm = try quic.retryafter q 3000
      let result = try recv alarm
      assert result.head.op == quic.WaitRetry && result.head.status == quic.Ok
      response.status = quic.Again
      stalls = stalls + 1
    } else accepted = accepted + wire.len - 8
    assert send output (encode response)
  }
  accepted == total && stalls == 4
}
