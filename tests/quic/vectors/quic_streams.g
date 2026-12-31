global st std.quic.streams.State = std.quic.streams.State { }

fn start = {
  std.quic.streams.init st
  std.quic.streams.configure st 65536 8192 8192 4
}

fn control kind int, id int, value int, end int -> bool = {
  var b = arr 32 byte
  var p = 0
  std.quic.packet.put b p id
  if kind == 4 || kind == 5 || kind == 17 then std.quic.packet.put b p value
  if kind == 4 then std.quic.packet.put b p end
  var cursor = 0
  std.quic.streams.frame st kind b[0..p] cursor == 0 && cursor == p
}

fn payload id int, off int, bytes str, fin bool -> bool = {
  var b = arr 2080 byte
  var p = 0
  std.quic.packet.put b p id
  std.quic.packet.put b p off
  std.quic.packet.put b p bytes.len
  for i in 0..bytes.len { b[p + i] = bytes[i] }
  var cursor = 0
  std.quic.streams.frame st (if fin then 15 else 14) b[0..p + bytes.len] cursor == 0 && cursor == p + bytes.len
}

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- Peer FIN closes its sending direction; ours can still write.
-- An old, reordered copy cannot reopen a retired stream.
fn delivery = {
  start ()
  assert std.quic.streams.open st == 0
  assert payload 0 5 "world" true
  assert (std.quic.streams.read st 0).status == std.quic.Again
  assert payload 0 5 "world" true
  assert st.recvbytes == 10
  assert !payload 0 4 "Xx" false
  assert !payload 0 10 "!" false
  assert !payload 0 8 "" true
  assert !control 4 0 9 8
  assert payload 0 0 "hello" false
  let got = std.quic.streams.read st 0
  assert got.status == std.quic.Ok && same got.bytes "helloworld"
  assert payload 0 0 "hello" false
  assert (std.quic.streams.read st 0).status == std.quic.Eof
  assert std.quic.streams.write st 0 "reply" == std.quic.Ok
  assert std.quic.streams.finish st 0 == std.quic.Ok
  assert std.quic.streams.write st 0 "x" == std.quic.Eof
  let out = std.quic.streams.next st
  assert out[0] == 15 && std.quic.streams.needed st out
  std.quic.streams.release st 0
  assert std.quic.streams.table[0][0].used
  std.quic.streams.acknowledge st out
  assert !std.quic.streams.table[0][0].used && !std.quic.streams.needed st out
  assert payload 0 0 "hello" false
  assert std.quic.streams.open st == 0 && std.quic.streams.table[0][0].id == 4
}

-- Receiving consumes absolute offsets including holes. Return credit
-- in batches. A duplicate never extends the window.
-- RESET's final size accounts for every hole and restores unread credit.
fn flow = {
  start ()
  std.quic.streams.configure st 700 1234 600 4
  assert std.quic.streams.open st == 0
  var data = arr 2048 byte
  for i in 0..data.len { data[i] = byte (i % 251) }
  for _ in 0..4 { assert std.quic.streams.write st 0 data == std.quic.Ok }
  assert std.quic.streams.write st 0 "x" == std.quic.Again
  let first = std.quic.streams.next st
  assert st.sentbytes == 600 && std.quic.streams.table[0][0].offered == 600
  assert (std.quic.streams.next st).len == 0
  assert control 17 0 2000 0
  let second = std.quic.streams.next st
  assert st.sentbytes == 700 && std.quic.streams.table[0][0].offered == 700
  std.quic.streams.acknowledge st second
  assert std.quic.streams.needed st first && std.quic.streams.table[0][0].inflight == 1
  std.quic.streams.acknowledge st first
  assert std.quic.streams.table[0][0].inflight == 0
  -- Exactly what left makes room, wherever in a page it ended.
  assert std.quic.streams.write st 0 data[0..700] == std.quic.Ok
  assert std.quic.streams.write st 0 "x" == std.quic.Again
  assert control 16 2000 0 0 && control 16 1 0 0
  let third = std.quic.streams.next st
  assert third.len <= std.quic.streams.FRAME_MAX && st.sentbytes == 1724
  let window = std.quic.streams.INITIAL
  let limit = std.quic.streams.RXDATA
  let advanced = 3 * window
  assert payload 0 (window - 1) "x" false
  assert !payload 0 window "y" false
  assert payload 0 0 data false
  assert same (std.quic.streams.read st 0).bytes data
  -- The peer filled its window, so it gets one twice as large at once.
  let more = std.quic.streams.next st
  assert more[0] == 17 && st.recvlimit == limit && std.quic.streams.table[0][0].rxlimit == 2048 + 2 * window
  for i in 1..8 {
    assert payload 0 (2048 * i) data[0..(if i == 7 then 2047 else 2048)] false
    let got = std.quic.streams.read st 0
    assert if i == 7 then got.bytes.len == 2048 && got.bytes[2047] == 120 else same got.bytes data
  }
  assert (std.quic.streams.next st)[0] == 16
  let maxstream = std.quic.streams.next st
  assert maxstream[0] == 17
  assert st.recvlimit == limit + 16384 && std.quic.streams.table[0][0].rxlimit == advanced
  assert payload 0 (advanced - 1) "z" false
  assert st.recvbytes == advanced
  assert payload 0 (advanced - 1) "z" false && st.recvbytes == advanced
  assert control 4 0 55 advanced && st.recvcredit == limit + advanced
  assert (std.quic.streams.read st 0).status == std.quic.StreamReset
  assert control 4 0 55 advanced && st.recvcredit == limit + advanced
  assert !control 4 0 55 (advanced - 1)
  assert control 5 0 81 0 && !std.quic.streams.needed st third
  assert std.quic.streams.finish st 0 == std.quic.StreamReset
  assert (std.quic.streams.next st)[0] == 16 && st.recvlimit == limit + advanced
  let r = std.quic.streams.next st
  assert r[0] == 4 && std.quic.streams.needed st r
  std.quic.streams.release st 0
  std.quic.streams.acknowledge st r
  assert !std.quic.streams.table[0][0].used && !std.quic.streams.needed st r
}

-- A peer may reset after its FIN while it waits for ACKs. Once every
-- byte is read, that cannot take back the end. Without the FIN it can.
fn latereset = {
  start ()
  assert std.quic.streams.open st == 0
  assert payload 0 0 "hello" true
  assert same (std.quic.streams.read st 0).bytes "hello"
  assert control 4 0 55 5
  assert (std.quic.streams.read st 0).status == std.quic.Eof
  assert control 4 0 55 5
  assert (std.quic.streams.read st 0).status == std.quic.Eof

  start ()
  assert std.quic.streams.open st == 0
  assert payload 0 0 "hello" false
  assert same (std.quic.streams.read st 0).bytes "hello"
  assert control 4 0 55 5
  assert (std.quic.streams.read st 0).status == std.quic.StreamReset
}

-- Send MAX_DATA before a batch fills if other streams leave only
-- one window free. Even one byte must be returned at the limit.
fn credit = {
  use std.quic
  start ()
  let limit = quic.streams.RXDATA
  st.recvcredit = st.recvlimit + 16383
  assert (quic.streams.next st).len == 0
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == limit + 16384
  st.recvbytes = st.recvlimit - quic.streams.WINDOW - 1
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st).len == 0
  st.recvbytes = st.recvbytes + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == limit + 16385
  st.recvbytes = st.recvlimit
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == limit + 16386
  assert (quic.streams.next st).len == 0
}

-- A frame owns its data after the small unsent ring wraps. FIN and every
-- byte before it need an ACK, in any order, before the sender is done.
fn sendwindow = {
  use std.quic
  start ()
  quic.streams.configure st 200000 200000 200000 4
  assert quic.streams.open st == 0
  let p = ref quic.streams.table[0][0]
  var data = arr 1024 byte
  assert quic.streams.write st 0 data == quic.Ok
  let held = quic.streams.next st
  for block in 1..128 {
    for i in 0..data.len { data[i] = byte block }
    assert quic.streams.write st 0 data == quic.Ok
    let frame = quic.streams.next st
    assert frame.len > data.len
    quic.streams.acknowledge st frame
  }
  assert p.inflight == 1 && p.offered == 131072
  var pos = 1
  assert quic.packet.number held pos == 0 && quic.packet.number held pos == 0
  assert quic.packet.number held pos == 1024 && held[pos] == 0
  assert quic.pool.held == 0 && quic.streams.needed st held

  -- Leave three bytes at the end of the ring. Both the write and the
  -- final STREAM frame must split at the same physical boundary.
  let boundary = 131072 + quic.streams.TXPAGES * quic.pool.PAGE
  while p.written < boundary - 3 {
    let n = quic.streams.minimum data.len (boundary - 3 - p.written)
    assert quic.streams.write st 0 data[0..n] == quic.Ok
    let frame = quic.streams.next st
    quic.streams.acknowledge st frame
  }
  assert quic.streams.write st 0 "abcdef" == quic.Ok
  assert quic.streams.finish st 0 == quic.Ok
  let last = quic.streams.next st
  assert last[0] == 15 && same last[last.len - 6..last.len] "abcdef"
  assert payload 0 0 "" true
  quic.streams.release st 0
  quic.streams.acknowledge st last
  assert p.used && !quic.streams.senddone p && quic.streams.needed st held
  quic.streams.acknowledge st held
  assert !p.used
}

-- Reject malformed length and byte accounted beyond the connection cap.
fn concurrency = {
  start ()
  for i in 0..4 { assert std.quic.streams.open st == i }
  assert std.quic.streams.open st == -1
  assert !payload 16 0 "" true
  assert control 18 5 0 0
  assert std.quic.streams.open st == 4 && std.quic.streams.open st == -1
  assert !payload 17 0 "" true
  assert !payload 3 0 "" true
  assert payload 13 0 "last" false
  for i in 0..4 {
    assert std.quic.streams.accept st == 5 + i
    assert std.quic.streams.table[0][5 + i].id == 4 * i + 1
  }
  assert std.quic.streams.accept st == -1
  assert control 5 1 21 0
  let reset = std.quic.streams.next st
  assert reset[0] == 4 && std.quic.streams.table[0][5].error == 21
  std.quic.streams.acknowledge st reset
  assert payload 1 0 "a" true
  assert same (std.quic.streams.read st 5).bytes "a"
  std.quic.streams.release st 5
  let max = std.quic.streams.next st
  assert max[0] == 18 && st.remotemax == 5
  assert payload 17 0 "next" false && std.quic.streams.accept st == 5
  assert std.quic.streams.reset st 5 == std.quic.Ok
  let r = std.quic.streams.next st
  let stop = std.quic.streams.next st
  assert r[0] == 4 && stop[0] == 5
  assert !payload 17 std.quic.streams.INITIAL "x" false
  assert control 4 17 0 std.quic.streams.INITIAL && !std.quic.streams.needed st stop
  assert !control 18 0x1000000000000001 0 0
  var cursor = 0
  var malformed = arr 4 byte
  malformed[2] = 2
  assert std.quic.streams.frame st 14 malformed cursor == std.quic.errors.FRAME_ENCODING
  st.recvlimit = st.recvbytes
  assert !payload 5 0 "x" false
}

fn unidirectional = {
  use std.quic
  start ()
  assert quic.streams.openuni st < 0 && !payload 3 0 "x" false
  st.remotemax = 0
  st.remotecredit = 0
  st.uniremotemax = 4
  st.unicredit = 4
  st.unidata = 8192
  assert control 19 3 0 0
  assert quic.streams.openuni st == 0
  assert (quic.streams.read st 0).status == quic.Invalid
  assert !payload 2 0 "" true
  assert quic.streams.write st 0 "ctrl" == quic.Ok
  assert same (quic.streams.next st)[4..8] "ctrl"
  assert payload 7 0 "hi" true
  assert quic.streams.acceptfrom st 3 == 1
  assert quic.streams.acceptfrom st 3 == 2
  assert !control 5 7 0 0 && !control 17 7 100 0
  assert quic.streams.write st 2 "x" == quic.Invalid
  assert same (quic.streams.read st 2).bytes "hi"
  quic.streams.release st 2
  assert (quic.streams.next st)[0] == 19
  assert quic.streams.sendstatus st 0 == quic.Ok
  assert control 5 2 0 0
  assert quic.streams.sendstatus st 0 == quic.StreamReset
}

-- Two connections can use the same stream slot. Neither the other
-- connection nor a later occupant can supply a missing byte.
fn isolation = {
  use std.quic
  start ()
  assert quic.streams.open st == 0 && payload 0 0 "a" false
  var other = quic.streams.State { bank = 1 }
  quic.streams.init other
  quic.streams.configure other 100 100 100 1
  assert quic.streams.open other == 0
  assert quic.streams.incoming other 0 0 "b" false false == 0
  assert same (quic.streams.read st 0).bytes "a"
  quic.streams.init other
  quic.streams.configure other 100 100 100 1
  assert quic.streams.open other == 0
  assert quic.streams.incoming other 0 1 "c" false false == 0
  assert (quic.streams.read other 0).status == quic.Again
  quic.streams.clear other
}

-- Take what a stream's window allows, one byte in each page, so every page
-- of the credit is in use while most of it is gaps.
fn sparse s ref std.quic.streams.State, index int = {
  use std.quic
  let p = ref quic.streams.table[s.bank][index]
  while p.highest < p.rxlimit {
    let pos = quic.streams.minimum (p.rxlimit - 1) (p.highest + quic.pool.PAGE - 1)
    assert quic.streams.incoming s index pos "g" false false == 0
  }
}

fn empty = {
  use std.quic
  quic.streams.clear st
  assert quic.pool.held == 0 && quic.pool.reserved == 0
}

-- Open streams until memory refuses. Every stream then uses all of its
-- credit at the worst cost in pages, and each still accepts a write.
-- Closing them returns every page, and the same number opens again.
fn capacity = {
  use std.quic
  for round in 0..2 {
    empty ()
    start ()
    quic.streams.configure st 0 0 0 1000
    var n = 0
    while quic.streams.open st >= 0 { n = n + 1 }
    assert n == quic.streams.LOCAL && st.budget == (n + quic.streams.PEERS) * quic.streams.INITIAL && st.promised == st.budget
    -- The larger budget reaches the peer as MAX_DATA.
    assert (quic.streams.next st)[0] == 16 && st.recvlimit == st.budget
    for i in 0..n { sparse st i }
    var data = arr 2048 byte
    for i in 0..n { assert quic.streams.write st i data == quic.Ok }
    assert quic.pool.held <= quic.pool.reserved && st.recvbytes == n * quic.streams.INITIAL
    if round == 0 then print "quic_streams: " n " streams, " (quic.pool.reserved * quic.pool.PAGE / 1024) " KiB reserved, " (quic.pool.held * quic.pool.PAGE / 1024) " KiB held\n"
    for i in 0..n {
      let id = quic.streams.table[0][i].id
      assert control 4 id 0 quic.streams.INITIAL
      quic.streams.release st i
      loop {
        let frame = quic.streams.next st
        assert frame.len > 0
        if frame[0] == 4 then {
          quic.streams.acknowledge st frame
          break
        }
      }
    }
    assert st.locals == 0 && st.span == 0 && quic.pool.held == 0
    assert quic.streams.open st == 0
  }
  empty ()
}

-- Streams that fill their windows and are never read again leave the
-- connection credit that others need, at any number of them.
fn stalled = {
  use std.quic
  start ()
  quic.streams.configure st 0 0 0 1000
  for i in 0..40 {
    assert quic.streams.open st == i
    -- Read whole windows for a while, so this one grows as far as it can.
    for _ in 0..8 {
      let p = ref quic.streams.table[0][i]
      while p.highest < p.rxlimit {
        let end = quic.streams.minimum p.rxlimit (p.highest + 1024)
        assert quic.streams.incoming st i p.highest (arr 1024 byte)[0..end - p.highest] false false == 0
      }
      while (quic.streams.read st i).status == quic.Ok { }
      loop { if (quic.streams.next st).len == 0 then break }
      assert p.rxlimit - p.base >= quic.streams.INITIAL
    }
    sparse st i
    assert st.recvlimit - st.recvbytes >= quic.streams.INITIAL
  }
  assert quic.streams.table[0][0].window == quic.streams.WINDOW && quic.streams.table[0][39].window < 2 * quic.streams.INITIAL
  empty ()
}

-- A lost connection's unread bytes stay readable. Its other pages, and
-- those past the first gap, go back at once, and the rest as it is read.
fn tails = {
  use std.quic
  start ()
  assert quic.streams.open st == 0 && quic.streams.open st == 1 && quic.streams.open st == 2
  var data = arr 1000 byte
  for i in 0..data.len { data[i] = byte (i % 249) }
  for i in 0..7 { assert payload 0 (i * 1000) data false }
  assert payload 0 9000 data false && payload 4 0 "end" true && payload 8 5 "gap" false
  assert same (quic.streams.read st 0).bytes[0..1000] data
  var tail = quic.streams.detach st 0
  var ended = quic.streams.detach st 1
  var gap = quic.streams.detach st 2
  quic.streams.clear st
  assert quic.pool.held == 4 && quic.pool.reserved == 4
  assert (quic.streams.readtail gap).status == quic.Lost
  let last = quic.streams.readtail ended
  assert last.status == quic.Ok && same last.bytes "end" && (quic.streams.readtail ended).status == quic.Eof
  assert quic.pool.reserved == 3
  -- Another connection opens beside them.
  start ()
  var pos = 2048
  loop {
    let got = quic.streams.readtail tail
    if got.status != quic.Ok then {
      assert got.status == quic.Lost && pos == 7000
      break
    }
    for b in got.bytes {
      assert b == byte (pos % 1000 % 249)
      pos = pos + 1
    }
  }
  empty ()
}

-- With the pool spent, a connection and a stream are refused and an open
-- stream keeps its two pages for writing. All of it works again after.
fn exhausted = {
  use std.quic
  start ()
  assert quic.streams.open st == 0
  let rest = quic.pool.PAGES - quic.pool.reserved
  assert quic.pool.reserve rest && quic.streams.open st == -1
  var other = quic.streams.State { bank = 1 }
  assert !quic.streams.limits other
  var data = arr 2048 byte
  assert quic.streams.write st 0 data == quic.Ok && quic.streams.write st 0 data == quic.Ok
  assert quic.streams.write st 0 "x" == quic.Again
  quic.pool.unreserve rest
  assert quic.streams.write st 0 "x" == quic.Ok && quic.streams.open st == 1 && quic.streams.limits other
  quic.streams.clear other
  empty ()
}

fn main = {
  isolation ()
  unidirectional ()
  delivery ()
  latereset ()
  flow ()
  credit ()
  sendwindow ()
  concurrency ()
  capacity ()
  stalled ()
  tails ()
  exhausted ()
  print "quic_streams: reorder, duplicate, FIN, reset, implicit open, flow-control bounds, ACK reordering and slot reclamation matched\n"
}
