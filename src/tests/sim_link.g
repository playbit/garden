-- Two QUIC ends over the simulated link (docs/sim.md, "The network"): the
-- production packets, recovery and streams, between two cells, with keys
-- both were given in place of a handshake. One sends TOTAL bytes on a
-- stream and ends it. The other checks every byte and its place.
--   python3 tools/sim.py run tests/sim/network_congestion.sim
const TOTAL int = 1048576

const REPORT int = 131072  -- a line each

const ZERO MonoTime = 0

global conn std.quic.transport.State

fn setup id int, now int = {
  use std.quic
  let s = ref conn
  s = quic.transport.State { result = quic.Ok, peersize = 12, probe = -1, idle = 30000000000, prefixid = -1, begun = now, lastrecv = now }
  s.local[0] = byte id
  s.peer[0] = byte (1 - id)
  s.hs.verified = true
  s.hs.params.ackdelayexponent = 3
  s.finishedsent = true
  var a = arr 32 byte
  var b = arr 32 byte
  a[0] = byte id
  b[0] = byte (1 - id)
  quic.keys.install s.hs.app a b
  quic.recovery.init s.loss 1200
  quic.recovery.discard s.loss 0
  quic.recovery.discard s.loss 1
  s.loss.confirmed = true
  s.loss.validated = true
  quic.streams.init s.stream
  quic.streams.configure s.stream quic.streams.RXDATA quic.streams.RXWINDOW quic.streams.RXWINDOW 1
  assert quic.streams.open s.stream == 0
}

fn model i int -> byte = byte ((i * 23 + i / 257) % 251)

-- The bytes that fit the stream now. The stream takes the end with the last.
fn fill written int -> int = {
  use std.quic
  var place = written
  var chunk = arr 1024 byte
  while place < TOTAL {
    for i in 0..chunk.len { chunk[i] = model (place + i) }
    let status = quic.streams.write conn.stream 0 chunk
    if status == quic.Again then return place
    assert status == quic.Ok
    place = place + chunk.len
    if place == TOTAL then assert quic.streams.finish conn.stream 0 == quic.Ok
  }
  place
}

-- What has arrived in order, checked, and whether the stream ended there.
fn drain read int -> int, bool = {
  use std.quic
  var place = read
  loop {
    let got = quic.streams.read conn.stream 0
    if got.status == quic.Again then return place, false
    if got.status == quic.Eof then return place, true
    assert got.status == quic.Ok
    for i in 0..got.bytes.len { assert got.bytes[i] == model (place + i) }
    let before = place
    place = place + got.bytes.len
    if place / REPORT != before / REPORT then print "received " place " bytes in order\n"
  }
}

-- Every packet the transport has for now, then its next datagram or its
-- deadline, whichever is first.
fn turn g ref std.quic.device.Grants, peer ref std.quic.device.Address = {
  use std.quic
  loop {
    let bytes = quic.transport.drive conn (monotime ())
    if bytes.len == 0 then break
    let _ = quic.device.sendpacket g peer bytes
  }
  select {
    recv g.packets message => {
      let packet = try message
      quic.transport.input conn packet[8..packet.len] (monotime ()) (walltime () / 1000000000)
      assert conn.result == quic.Ok
    }
    until (ZERO + quic.transport.deadline conn * 1ns) => { }
  }
}

fn grants startup cap Mailbox -> std.quic.device.Grants = {
  let udp, packets = std.mailbox.split arr byte startup
  let _, calls = channel std.quic.Request
  std.quic.device.Grants { udp, packets, calls }
}
