const MS int = 1000000

fn acknowledge s ref std.quic.recovery.State, space int, lo int, hi int, delay int, now int, e ref std.quic.recovery.Events = {
  var ranges = arr 1 std.quic.recovery.Range
  ranges[0] = std.quic.recovery.Range { lo, hi }
  assert std.quic.recovery.ack s space ranges delay now e
}

-- Initial ACK delay is ignored, even with a deliberately huge value.
-- ACK delay clamps to 25ms: adjusted RTT 140ms, prior RTT 100ms.
fn timing = {
  var s = std.quic.recovery.State { }
  var e = std.quic.recovery.Events { }
  std.quic.recovery.init s 1200
  assert s.window == 12000
  let first = std.quic.recovery.timer s 0
  assert first.time == 999 * MS && first.space == 0 && !first.loss
  assert (std.quic.recovery.timer s (100 * MS)).time == first.time
  std.quic.recovery.expire s first (998 * MS) e
  assert !e.probe
  std.quic.recovery.expire s first (999 * MS) e
  assert e.probe && e.lost.len == 0 && s.backoff == 1 && s.window == 12000
  assert std.quic.recovery.sent s 0 0 (999 * MS) 1200 true
  assert (std.quic.recovery.timer s (999 * MS)).time == 2997 * MS
  acknowledge s 0 0 0 std.quic.recovery.NEVER (1099 * MS) e
  assert e.acked.len == 1 && e.acked[0] == 0 && e.lost.len == 0
  assert s.smoothed == 100 * MS && s.minimum == 100 * MS && s.variance == 50 * MS
  assert s.backoff == 1 && s.flight == 0
  s.handshakekeys = true
  std.quic.recovery.discard s 0
  let probe = std.quic.recovery.timer s (1100 * MS)
  assert probe.space == 1 && probe.time == 1399 * MS
  assert std.quic.recovery.sent s 1 0 (1100 * MS) 80 true
  acknowledge s 1 0 0 0 (1200 * MS) e
  assert s.validated && (std.quic.recovery.timer s (1200 * MS)).time == -1
  assert std.quic.recovery.sent s 2 0 (1200 * MS) 80 true
  assert (std.quic.recovery.timer s (1200 * MS)).time == -1
  s.confirmed = true
  let app = std.quic.recovery.timer s (1200 * MS)
  assert app.space == 2 && app.time == 1475 * MS
  acknowledge s 2 0 0 (90 * MS) (1365 * MS) e
  assert s.latest == 165 * MS && s.minimum == 100 * MS && s.smoothed == 105 * MS && s.variance == 38125000
  assert std.quic.recovery.delayns 125 3 == MS
  assert std.quic.recovery.delayns 0x3fffffffffffffff 20 == std.quic.recovery.NEVER
}

-- One packet threshold loss with later packets still in flight.
-- Duplicated ACKs cannot grow cwnd, deliver frames twice, or reset timers.
fn congestion = {
  var s = std.quic.recovery.State { }
  var e = std.quic.recovery.Events { }
  std.quic.recovery.init s 1200
  s.confirmed = true
  for i in 0..10 {
    assert std.quic.recovery.cansend s 1200
    assert std.quic.recovery.sent s 2 i MS 1200 true
  }
  assert !std.quic.recovery.cansend s 1 && std.quic.recovery.cansend s 0
  acknowledge s 2 0 9 0 (101 * MS) e
  assert e.acked.len == 10 && e.lost.len == 0 && s.window == 24000
  for i in 10..30 { assert std.quic.recovery.sent s 2 i (102 * MS) 1200 true }
  acknowledge s 2 13 13 0 (103 * MS) e
  assert e.lost.len == 1 && e.lost[0] == 10 && s.flight == 21600
  assert s.window == 12000 && s.threshold == s.window && s.recovery == 103 * MS
  acknowledge s 2 13 13 0 (104 * MS) e
  assert e.acked.len == 0 && e.lost.len == 0 && s.flight == 21600
  let next = std.quic.recovery.timer s (104 * MS)
  assert next.loss && next.space == 2 && next.time > 104 * MS
  std.quic.recovery.expire s next next.time e
  assert e.lost.len == 2 && e.lost[0] == 11 && e.lost[1] == 12
  assert !e.probe && s.window == 12000 && s.flight == 19200
  acknowledge s 2 14 29 0 (next.time + MS) e
  assert e.acked.len == 16 && e.lost.len == 0 && s.flight == 0 && s.window == 12000
  for i in 30..40 { assert std.quic.recovery.sent s 2 i (next.time + 2 * MS) 1200 true }
  acknowledge s 2 30 39 0 (next.time + 3 * MS) e
  assert s.window == 13200 && s.credit == 0
}

fn bounds = {
  var s = std.quic.recovery.State { }
  var e = std.quic.recovery.Events { }
  std.quic.recovery.init s 1200
  for i in 0..96 { assert std.quic.recovery.sent s 1 i 0 1 true }
  assert !std.quic.recovery.cansend s 1
  for i in 96..128 { assert std.quic.recovery.sent s 1 i 0 1 true }
  assert !std.quic.recovery.sent s 1 128 0 1 true
  assert std.quic.recovery.cansend s 0 && std.quic.recovery.sent s 1 128 0 0 false
  assert !std.quic.recovery.sent s 1 130 0 0 false
  var r = arr 2 std.quic.recovery.Range
  r[0] = std.quic.recovery.Range { 127, 129 }
  assert !std.quic.recovery.ack s 1 r 0 MS e
  r[0] = std.quic.recovery.Range { 127, 128 }
  r[1] = std.quic.recovery.Range { 126, 126 }
  assert !std.quic.recovery.ack s 1 r 0 MS e
  assert s.flight == 128 && s.spaces[1].largest == -1 && s.npackets == 128
  r[1] = std.quic.recovery.Range { 0, 123 }
  assert std.quic.recovery.ack s 1 r 0 MS e
  assert e.acked.len == 125 && e.lost.len == 2 && s.flight == 1
  assert s.latest == MS && s.validated
  std.quic.recovery.discard s 1
  assert s.flight == 0 && s.npackets == 0 && s.spaces[1].retired
  assert !std.quic.recovery.sent s 1 129 MS 1 true && !std.quic.recovery.ack s 1 r 0 MS e
}

-- An RTT sample precedes both endpoints. Seven consecutive lost
-- packets span 600ms, more than three application-data PTOs.
-- Prior to the first RTT sample, a long loss span halves cwnd once.
fn persistent = {
  var s = std.quic.recovery.State { }
  var e = std.quic.recovery.Events { }
  std.quic.recovery.init s 1200
  s.confirmed = true
  assert std.quic.recovery.sent s 2 0 0 1200 true
  acknowledge s 2 0 0 0 (10 * MS) e
  for i in 1..9 { assert std.quic.recovery.sent s 2 i (i * 100 * MS) 1200 true }
  acknowledge s 2 8 8 0 (810 * MS) e
  assert e.lost.len == 7 && s.window == 2400 && s.flight == 0
  std.quic.recovery.init s 1200
  s.confirmed = true
  assert std.quic.recovery.sent s 2 0 0 1200 true
  assert std.quic.recovery.sent s 2 1 (500 * MS) 1200 true
  assert std.quic.recovery.sent s 2 2 (999 * MS) 1200 true
  acknowledge s 2 2 2 0 (1000 * MS) e
  assert s.window == 6000 && e.lost.len == 2
}

-- Rejecting 0-RTT leaves the handshake timer, congestion window and
-- next application packet number available for one 1-RTT retransmission.
fn early = {
  var s = std.quic.recovery.State { }
  std.quic.recovery.init s 1200
  assert std.quic.recovery.sent s 2 0 0 120 true
  let timer = std.quic.recovery.timer s 0
  assert timer.time == 999 * MS && timer.space == 0 && !timer.loss
  assert std.quic.recovery.sent s 0 0 0 1200 true
  std.quic.recovery.discard s 2
  assert s.flight == 1200 && s.window == 12000 && s.npackets == 1
  assert s.spaces[2].next == 1 && !s.spaces[2].retired
  assert std.quic.recovery.sent s 2 1 MS 120 true
}

-- Reordering and duplicate delivery must not move the timestamp of the
-- largest acknowledged packet. Keep the measured delay even above 25 ms.
fn reportdelay = {
  use std.quic.history std.quic.packet
  var h = history.State { }
  assert history.record h 3 MS && history.record h 5 (2 * MS)
  assert history.record h 4 (3 * MS) && !history.record h 5 (4 * MS)
  let frame = history.encode h 1 (34 * MS + 7999)
  var p = 0
  assert packet.number frame p == 2 && packet.number frame p == 5
  assert packet.number frame p == 4000
}

fn sendlimits = {
  use std.quic.recovery
  var s = recovery.State { }
  var e = recovery.Events { }
  recovery.init s 1200
  for i in 0..10 {
    assert recovery.sendat s == 0
    assert recovery.sent s 0 i 0 1200 true
  }
  assert recovery.sendat s == MS / 10 && !recovery.cansend s 1200
  assert recovery.sent s 2 0 0 0 false
  acknowledge s 2 0 0 0 MS e
  assert s.firstsample < 0 && recovery.sendat s == MS / 10
  s.handshakekeys = true
  let a = recovery.timer s MS
  assert a.space == 1 && !a.loss
  recovery.expire s a a.time e
  assert e.probe
}

-- A full initial flight doubles the window. After the first sample,
-- both an idle restart and a late wake respect the same burst bound.
fn pacing = {
  use std.quic.recovery
  var s = recovery.State { }
  var e = recovery.Events { }
  recovery.init s 1200
  for i in 0..10 { assert recovery.sent s 2 i 0 1200 true }
  acknowledge s 2 0 9 0 MS e
  assert s.window == 24000 && recovery.spacing s == 50000
  let now = 20 * MS
  for i in 10..20 {
    assert recovery.sendat s <= now
    assert recovery.sent s 2 i now 100 true
  }
  assert recovery.sendat s == now + 50000
  assert recovery.sent s 2 20 now 0 false
  assert recovery.sendat s == now + 50000
  for i in 21..23 {
    assert recovery.sendat s <= now + 125000
    assert recovery.sent s 2 i (now + 125000) 100 true
  }
  assert recovery.sendat s == now + 150000
  s.window = 12000
  assert recovery.sendat s == now + 200000
  s.smoothed = 0
  assert recovery.spacing s == 1
  assert recovery.sent s 2 23 (recovery.NEVER - 1) 100 true
  for i in 24..33 { assert recovery.sent s 2 i (recovery.NEVER - 1) 100 true }
  assert recovery.sendat s == recovery.NEVER
}

fn sparseacks = {
  use std.quic.recovery
  var s = recovery.State { }
  var e = recovery.Events { }
  recovery.init s 1200
  assert recovery.sent s 2 0 0 100 true
  for n in 1..131 { assert recovery.sent s 2 n 0 0 false }
  -- The ACK-only send time for PN 2 was overwritten by PN 130.
  acknowledge s 2 0 2 0 MS e
  assert e.acked.len == 1 && s.firstsample < 0
  acknowledge s 2 130 130 0 (2 * MS) e
  assert e.acked.len == 0 && s.firstsample < 0
  recovery.init s 1200
  s.confirmed = true
  assert recovery.sent s 2 0 0 1200 true
  acknowledge s 2 0 0 0 (10 * MS) e
  for n in 1..5 { assert recovery.sent s 2 n (20 * n * MS) 1200 true }
  acknowledge s 2 4 4 0 (90 * MS) e
  assert s.window == 6000 && e.lost.len == 3
  -- This loss report is separated from the first one by acknowledged
  -- PN 4. The long time between the two short runs cannot collapse cwnd.
  for n in 5..9 { assert recovery.sent s 2 n ((450 + 10 * n) * MS) 1200 true }
  acknowledge s 2 8 8 0 (540 * MS) e
  assert e.lost.len == 3 && s.window == 3000
}

fn main = {
  sendlimits ()
  pacing ()
  sparseacks ()
  reportdelay ()
  early ()
  timing ()
  congestion ()
  bounds ()
  persistent ()
  print "quic_recovery: RFC 9002 RTT, loss timers, PTO, NewReno, persistent congestion, bounded ACKs and discard matched\n"
}
