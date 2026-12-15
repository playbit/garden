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
  assert st.slots[0].used
  std.quic.streams.acknowledge st out
  assert !st.slots[0].used && !std.quic.streams.needed st out
  assert payload 0 0 "hello" false
  assert std.quic.streams.open st == 0 && st.slots[0].id == 4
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
  assert st.sentbytes == 600 && st.slots[0].offered == 600
  assert (std.quic.streams.next st).len == 0
  assert control 17 0 2000 0
  let second = std.quic.streams.next st
  assert st.sentbytes == 700 && st.slots[0].offered == 700
  std.quic.streams.acknowledge st second
  assert !std.quic.streams.needed st second && std.quic.streams.needed st first
  assert std.quic.streams.write st 0 data[0..700] == std.quic.Ok
  assert std.quic.streams.write st 0 "x" == std.quic.Again
  std.quic.streams.acknowledge st first
  std.quic.streams.acknowledge st first
  assert st.slots[0].acked == 700
  assert std.quic.streams.write st 0 "x" == std.quic.Again
  assert control 16 2000 0 0 && control 16 1 0 0
  let third = std.quic.streams.next st
  assert third.len <= std.quic.streams.FRAME_MAX && st.sentbytes == 1724
  assert payload 0 8191 "x" false
  assert !payload 0 8192 "y" false
  assert payload 0 0 data false
  assert same (std.quic.streams.read st 0).bytes data
  let more = std.quic.streams.next st
  assert more[0] == 14 && st.recvlimit == 65536 && st.slots[0].rxlimit == 8192
  assert payload 0 2048 data false
  assert same (std.quic.streams.read st 0).bytes data
  let maxstream = std.quic.streams.next st
  assert maxstream[0] == 17
  assert st.recvlimit == 65536 && st.slots[0].rxlimit == 12288
  assert payload 0 12287 "z" false
  assert st.recvbytes == 12288
  assert payload 0 12287 "z" false && st.recvbytes == 12288
  assert control 4 0 55 12288 && st.recvcredit == 77824
  assert (std.quic.streams.read st 0).status == std.quic.StreamReset
  assert control 4 0 55 12288 && st.recvcredit == 77824
  assert !control 4 0 55 12287
  assert control 5 0 81 0 && !std.quic.streams.needed st third
  assert std.quic.streams.finish st 0 == std.quic.StreamReset
  let r = std.quic.streams.next st
  assert r[0] == 4 && std.quic.streams.needed st r
  std.quic.streams.release st 0
  std.quic.streams.acknowledge st r
  assert !st.slots[0].used && !std.quic.streams.needed st r
}

-- Send MAX_DATA before a batch fills if other streams leave only
-- one window free. Even one byte must be returned at the limit.
fn credit = {
  use std.quic
  start ()
  st.recvcredit = st.recvlimit + 16383
  assert (quic.streams.next st).len == 0
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == 81920
  st.recvbytes = st.recvlimit - 8193
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st).len == 0
  st.recvbytes = st.recvbytes + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == 81921
  st.recvbytes = st.recvlimit
  st.recvcredit = st.recvcredit + 1
  assert (quic.streams.next st)[0] == 16 && st.recvlimit == 81922
  assert (quic.streams.next st).len == 0
}

-- Fill the recovery slots while the oldest frame waits for an ACK. The
-- frame owns its data after the small unsent ring wraps. Duplicate ACKs
-- from this lifetime must not acknowledge bytes in a recycled frame slot.
fn sendwindow = {
  use std.quic
  start ()
  quic.streams.configure st 200000 200000 200000 4
  assert quic.streams.open st == 0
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
  assert st.slots[0].acked == 0 && st.slots[0].offered == 131072
  var pos = 1
  assert quic.packet.number held pos == 0 && quic.packet.number held pos == 0
  assert quic.packet.number held pos == 1024 && held[pos] == 0 && st.slots[0].tx[0] != 0
  assert quic.streams.needed st held && quic.streams.write st 0 "abc" == quic.Ok
  assert (quic.streams.next st).len == 0
  quic.streams.acknowledge st held
  assert st.slots[0].acked == 131072 && !quic.streams.needed st held
  let first = quic.streams.next st
  assert quic.streams.write st 0 "def" == quic.Ok
  let second = quic.streams.next st
  quic.streams.acknowledge st second
  quic.streams.acknowledge st held
  assert st.slots[0].acked == 131072 && quic.streams.needed st first && !quic.streams.needed st second
  quic.streams.acknowledge st first
  assert st.slots[0].acked == 131078

  -- Leave three bytes at the end of the ring. Both the write and the
  -- final STREAM frame must split at the same physical boundary.
  let boundary = 131072 + st.slots[0].tx.len
  while st.slots[0].written < boundary - 3 {
    let n = quic.streams.minimum data.len (boundary - 3 - st.slots[0].written)
    assert quic.streams.write st 0 data[0..n] == quic.Ok
    let frame = quic.streams.next st
    quic.streams.acknowledge st frame
  }
  assert quic.streams.write st 0 "abcdef" == quic.Ok
  assert quic.streams.finish st 0 == quic.Ok
  let last = quic.streams.next st
  assert last[0] == 15 && same last[last.len - 6..last.len] "abcdef"
}

-- Reject malformed length and byte accounted beyond the connection cap.
fn concurrency = {
  start ()
  for i in 0..4 { assert std.quic.streams.open st == i }
  assert std.quic.streams.open st == -1
  assert !payload 16 0 "" true
  assert control 18 6 0 0
  assert std.quic.streams.open st == 4 && std.quic.streams.open st == -1
  assert !payload 17 0 "" true
  assert !payload 3 0 "" true
  assert payload 13 0 "last" false
  for i in 0..4 {
    assert std.quic.streams.accept st == 5 + i
    assert st.slots[5 + i].id == 4 * i + 1
  }
  assert std.quic.streams.accept st == -1
  assert control 5 1 21 0
  let reset = std.quic.streams.next st
  assert reset[0] == 4 && st.slots[5].error == 21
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
  assert !payload 17 8192 "x" false
  assert control 4 17 0 8192 && !std.quic.streams.needed st stop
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
  assert quic.streams.acceptfrom st 3 == 5
  assert quic.streams.acceptfrom st 3 == 6
  assert !control 5 7 0 0 && !control 17 7 100 0
  assert quic.streams.write st 6 "x" == quic.Invalid
  assert same (quic.streams.read st 6).bytes "hi"
  quic.streams.release st 6
  assert (quic.streams.next st)[0] == 19
  assert quic.streams.sendstatus st 0 == quic.Ok
  assert control 5 2 0 0
  assert quic.streams.sendstatus st 0 == quic.StreamReset
}

fn main = {
  unidirectional ()
  delivery ()
  flow ()
  credit ()
  sendwindow ()
  concurrency ()
  print "quic_streams: reorder, duplicate, FIN, reset, implicit open, flow-control bounds, ACK reordering and slot reclamation matched\n"
}
