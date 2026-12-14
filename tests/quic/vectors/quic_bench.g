-- Both established endpoints run in one cell. Advance a synthetic packet
-- clock between turns, measuring actual execution separately. One turn
-- hands a bounded batch to the other endpoint before returning feedback.
fn transfer depth int = {
  use std.quic quic_schedule
  quic_schedule.setup 0
  quic_schedule.setup 1
  let tx = ref quic_schedule.endpoints[0]
  let rx = ref quic_schedule.endpoints[1]
  var data = arr 2048 byte
  for i in 0..data.len { data[i] = byte (i % 251) }
  var written = 0
  var read = 0
  var forward = 0
  var reverse = 0
  let size = 8 * 1024 * 1024
  let start = monotime ()
  for turn in 1..32769 {
    let now = turn * 1000000
    for _ in 0..4 {
      if written == size then break
      store data 0 written
      let status = quic.transport.write tx 0 data
      if status == quic.Again then break
      assert status == quic.Ok
      written = written + data.len
    }
    for _ in 0..depth {
      let pkt = quic.transport.drive tx now
      if pkt.len == 0 then break
      quic.transport.input rx pkt now 1800000000
      forward = forward + 1
    }
    for _ in 0..4 {
      let got = quic.transport.read rx 0
      if got.status == quic.Again then break
      assert got.status == quic.Ok && got.bytes.len > 0
      for b in got.bytes {
        let pos = read % data.len
        if pos == 0 then store data 0 read
        assert b == data[pos]
        read = read + 1
      }
    }
    for _ in 0..10 {
      let pkt = quic.transport.drive rx now
      if pkt.len == 0 then break
      quic.transport.input tx pkt now 1800000000
      reverse = reverse + 1
    }
    assert tx.result == quic.Ok && rx.result == quic.Ok
    if read == size then {
      let elapsed = int ((monotime () - start) / 1us)
      print "quic_bench: " read " bytes in " elapsed " us, batch " depth ", turns " turn ", packets " forward "/" reverse "\n"
      return
    }
  }
  panic "incomplete transfer"
}

fn main = {
  transfer 1
  transfer 8
}
