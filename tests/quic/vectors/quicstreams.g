global st quic.streams.State = quic.streams.State { }

fn start = {
  quic.streams.init st
  quic.streams.configure st 65536 8192 8192 4
}

fn control kind int, id int, value int, end int -> bool = {
  var b = arr 32 byte
  var p = 0
  quic.packet.put b p id
  if kind == 4 || kind == 5 || kind == 17 then quic.packet.put b p value
  if kind == 4 then quic.packet.put b p end
  var cursor = 0
  quic.streams.frame st kind b[0..p] cursor == 0 && cursor == p
}

fn payload id int, off int, bytes str, fin bool -> bool = {
  var b = arr 2080 byte
  var p = 0
  quic.packet.put b p id
  quic.packet.put b p off
  quic.packet.put b p bytes.len
  for i in 0..bytes.len { b[p + i] = bytes[i] }
  var cursor = 0
  quic.streams.frame st (if fin then 15 else 14) b[0..p + bytes.len] cursor == 0 && cursor == p + bytes.len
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
  assert quic.streams.open st == 0
  assert payload 0 5 "world" true
  assert (quic.streams.read st 0).status == quic.Again
  assert payload 0 5 "world" true
  assert st.recvbytes == 10
  assert !payload 0 4 "Xx" false
  assert !payload 0 10 "!" false
  assert !payload 0 8 "" true
  assert !control 4 0 9 8
  assert payload 0 0 "hello" false
  let got = quic.streams.read st 0
  assert got.status == quic.Ok && same got.bytes "helloworld"
  assert payload 0 0 "hello" false
  assert (quic.streams.read st 0).status == quic.Eof
  assert quic.streams.write st 0 "reply" == quic.Ok
  assert quic.streams.finish st 0 == quic.Ok
  assert quic.streams.write st 0 "x" == quic.Eof
  let out = quic.streams.next st
  assert out[0] == 15 && quic.streams.needed st out
  quic.streams.release st 0
  assert st.slots[0].used
  quic.streams.acknowledge st out
  assert !st.slots[0].used && !quic.streams.needed st out
  assert payload 0 0 "hello" false
  assert quic.streams.open st == 0 && st.slots[0].id == 4
}

-- Receiving consumes absolute offsets including holes. Reading 2048
-- credits both the connection and the stream; pure retransmits credit neither.
-- RESET's final size accounts for every hole and restores unread credit.
fn flow = {
  start ()
  quic.streams.configure st 700 1234 600 4
  assert quic.streams.open st == 0
  var data = arr 2048 byte
  for i in 0..data.len { data[i] = byte (i % 251) }
  for i in 0..4 { assert quic.streams.write st 0 data == quic.Ok }
  assert quic.streams.write st 0 "x" == quic.Again
  let first = quic.streams.next st
  assert st.sentbytes == 600 && st.slots[0].offered == 600
  assert (quic.streams.next st).len == 0
  assert control 17 0 2000 0
  let second = quic.streams.next st
  assert st.sentbytes == 700 && st.slots[0].offered == 700
  quic.streams.acknowledge st second
  assert !quic.streams.needed st second && quic.streams.needed st first
  assert quic.streams.write st 0 "x" == quic.Again
  quic.streams.acknowledge st first
  quic.streams.acknowledge st first
  assert st.slots[0].acked == 700
  assert quic.streams.write st 0 "x" == quic.Ok
  assert control 16 2000 0 0 && control 16 1 0 0
  let third = quic.streams.next st
  assert third.len <= 950 && st.sentbytes == 1624
  assert payload 0 8191 "x" false
  assert !payload 0 8192 "y" false
  assert payload 0 0 data false
  assert same (quic.streams.read st 0).bytes data
  let maxdata = quic.streams.next st
  let maxstream = quic.streams.next st
  assert maxdata[0] == 16 && maxstream[0] == 17
  assert st.recvlimit == 67584 && st.slots[0].rxlimit == 10240
  assert payload 0 10239 "z" false
  assert st.recvbytes == 10240
  assert payload 0 10239 "z" false && st.recvbytes == 10240
  assert control 4 0 55 10240 && st.recvcredit == 75776
  assert (quic.streams.read st 0).status == quic.StreamReset
  assert control 4 0 55 10240 && st.recvcredit == 75776
  assert !control 4 0 55 10239
  assert control 5 0 81 0 && !quic.streams.needed st third
  assert quic.streams.finish st 0 == quic.StreamReset
  let update = quic.streams.next st
  let r = quic.streams.next st
  assert r[0] == 4 && quic.streams.needed st r
  quic.streams.release st 0
  quic.streams.acknowledge st r
  assert !st.slots[0].used && !quic.streams.needed st r
}

-- Reject malformed length and byte accounted beyond the connection cap.
fn concurrency = {
  start ()
  for i in 0..4 { assert quic.streams.open st == i }
  assert quic.streams.open st == -1
  assert !payload 16 0 "" true
  assert !payload 17 0 "" true
  assert !payload 3 0 "" true
  assert payload 13 0 "last" false
  for i in 0..4 {
    assert quic.streams.accept st == 4 + i
    assert st.slots[4 + i].id == 4 * i + 1
  }
  assert quic.streams.accept st == -1
  assert control 5 1 21 0
  let reset = quic.streams.next st
  assert reset[0] == 4 && st.slots[4].error == 21
  quic.streams.acknowledge st reset
  assert payload 1 0 "a" true
  assert same (quic.streams.read st 4).bytes "a"
  quic.streams.release st 4
  let max = quic.streams.next st
  assert max[0] == 18 && st.remotemax == 5
  assert payload 17 0 "next" false && quic.streams.accept st == 4
  assert quic.streams.reset st 4 == quic.Ok
  let r = quic.streams.next st
  let stop = quic.streams.next st
  assert r[0] == 4 && stop[0] == 5
  assert !payload 17 8192 "x" false
  assert control 4 17 0 8192 && !quic.streams.needed st stop
  assert !control 18 0x1000000000000001 0 0
  var cursor = 0
  var malformed = arr 4 byte
  malformed[2] = 2
  assert quic.streams.frame st 14 malformed cursor == quic.errors.FRAME_ENCODING
  st.recvlimit = st.recvbytes
  assert !payload 5 0 "x" false
}

fn main = {
  delivery ()
  flow ()
  concurrency ()
  print "quicstreams: reorder, duplicate, FIN, reset, implicit open, flow-control bounds, ACK reordering and slot reclamation matched\n"
}
