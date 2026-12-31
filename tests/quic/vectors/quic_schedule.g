-- Start on an established bidirectional stream. Both ends run the real
-- packet, ACK, recovery and stream paths; the byte and credit oracle does not.
global endpoints arr 2 std.quic.transport.State

type Delivery = rec bytes arr 1452 byte, size int, due int, duplicate bool
global network arr 16 Delivery
global seed int
global random int
global trace buffer int

fn choose n int -> int = {
  random = (random * 48271) % 2147483647
  random % n
}

fn check ok bool, step int = {
  if !ok then {
    print "quic_schedule seed " seed " failed at tick " step "\n"
    print "sends (tick * 100 + direction * 10 + delay, 0=drop, negative=duplicate):\n"
    for event in trace { print event " " }
    print "\n"
    assert false
  }
}

fn setup id int = {
  use std.quic
  let s = ref endpoints[id]
  s.stream.bank = id
  quic.streams.clear s.stream
  s = quic.transport.State { result = quic.Ok, peersize = 12, probe = -1, idle = 30000000000, prefixid = -1 }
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
  s.stream.bank = id
  quic.streams.init s.stream
  quic.streams.configure s.stream quic.streams.RXDATA quic.streams.INITIAL quic.streams.INITIAL 1
  assert quic.streams.open s.stream == 0
}

fn sendpacket id int, tick int, now int = {
  let bytes = std.quic.transport.drive endpoints[id] now
  if bytes.len == 0 then return
  let delay = if tick < 64 then choose 6 else 1
  let duplicate = tick < 64 && choose 3 == 0
  let event = tick * 100 + id * 10 + delay
  push trace (if duplicate && delay != 0 then -event else event)
  if delay == 0 then return
  let slot = id * 8 + tick % 8
  check (network[slot].size == 0) tick
  let d = ref network[slot]
  d.size = bytes.len
  d.due = tick + delay
  d.duplicate = duplicate
  for i in 0..bytes.len { d.bytes[i] = bytes[i] }
}

fn schedule initial int = {
  use std.quic
  seed = initial
  random = initial
  trace = buffer int
  setup 0
  setup 1
  for i in 0..network.len { network[i] = Delivery { } }
  var model = arr 12317 byte
  for i in 0..model.len { model[i] = byte ((i * 23 + seed + i / 257) % 251) }
  let tx = ref endpoints[0].stream
  let rx = ref endpoints[1].stream
  var written = 0
  var read = 0
  var reset = false
  let cancel = seed % 2 == 0
  for tick in 1..2048 {
    let now = tick * 2000000
    if !reset && written < model.len then {
      let n = quic.recovery.smaller (model.len - written) 1751
      let status = quic.streams.write tx 0 model[written..written + n]
      check (status == quic.Ok || status == quic.Again) tick
      if status == quic.Ok then {
        written = written + n
        if written == model.len && !cancel then check (quic.streams.finish tx 0 == quic.Ok) tick
      }
    }
    if cancel && !reset && tx.sentbytes >= 4096 then {
      check (quic.streams.reset tx 0 == quic.Ok) tick
      reset = true
    }
    sendpacket 0 tick now
    if tick % 3 == 0 then sendpacket 1 tick now
    for i in 0..network.len {
      let d = ref network[i]
      if d.size == 0 || d.due != tick then continue
      let dest = ref endpoints[1 - i / 8]
      quic.transport.input dest d.bytes[0..d.size] now 1800000000
      if d.duplicate then quic.transport.input dest d.bytes[0..d.size] now 1800000000
      check (dest.result == quic.Ok) tick
      d.size = 0
    }
    let got = quic.streams.read rx 0
    if got.status == quic.Ok then {
      check (got.bytes.len > 0 && read + got.bytes.len <= model.len) tick
      for i in 0..got.bytes.len { check (got.bytes[i] == model[read + i]) tick }
      read = read + got.bytes.len
    }
    check (rx.recvbytes <= tx.sentbytes && tx.sentbytes <= written) tick
    if got.status == quic.StreamReset || got.status == quic.Eof then {
      let final = if cancel then tx.sentbytes else model.len
      check (if cancel then reset && got.status == quic.StreamReset else got.status == quic.Eof && read == model.len) tick
      check (quic.streams.table[1][0].final == final && rx.recvbytes == final && rx.recvcredit == quic.streams.RXDATA + final) tick
      if cancel && !quic.streams.table[0][0].resetacked || !cancel && (!quic.streams.table[0][0].finacked || quic.streams.table[0][0].inflight != 0) then continue
      -- A second terminal frame that agrees is harmless. A different
      -- final size is FINAL_SIZE_ERROR even after EOF or remote reset.
      var frame = arr 16 byte
      for delta in 0..2 {
        var p = 0
        quic.packet.put frame p 0
        quic.packet.put frame p 0
        quic.packet.put frame p (final + delta)
        var cursor = 0
        let code = quic.streams.frame rx 4 frame[0..p] cursor
        check (code == (if delta == 0 then 0 else quic.errors.FINAL_SIZE)) tick
      }
      return
    }
    check (got.status == quic.Again || got.status == quic.Ok) tick
    check (rx.recvcredit == quic.streams.RXDATA + read) tick
  }
  check false 2048
}

fn run count int = {
  for i in 0..count { schedule (1 + i * 7919) }
  print "quic_schedule: " count " deterministic schedules passed\n"
}

-- One lost PATH_RESPONSE must still count towards congestion and arm
-- PTO. The probe carries a PING; only a new challenge earns a response.
fn pathresponse = {
  use std.quic std.quic.transport
  setup 0
  setup 1
  let conn = ref endpoints[0]
  let other = ref endpoints[1]
  var challenge = arr 9 byte
  challenge[0] = 26
  for i in 1..9 { challenge[i] = byte (i * 17) }
  let packet = quic.packet.seal other.hs.app.write quic.packet.Application false 0 conn.local "" "" challenge false
  transport.input conn packet 100 0
  var reply = transport.drive conn 100
  assert reply.len == 1200 && conn.loss.flight == 1200
  if let parsed = quic.packet.header reply 12 then {
    var h = parsed
    if let plain = quic.packet.unprotect reply h other.hs.app.read 0 then {
      let body = reply[plain.offset..plain.offset + plain.length]
      var p = 0
      assert quic.packet.number body p == 2
      for _ in 0..4 { assert quic.packet.number body p == 0 }
      assert quic.packet.number body p == 27
      assert quic_crypto.same body[p..p + 8] challenge[1..9]
    } else assert false
  } else assert false
  let probe = transport.drive conn (transport.deadline conn)
  assert probe.len > 0 && probe.len < 1200
}

fn main = {
  pathresponse ()
  run 8
}
