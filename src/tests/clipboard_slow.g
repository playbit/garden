-- The driver can pause one reader of a large offer while a second reads it.
fn delay d Duration = {
  let until = monotime () + d
  while monotime () < until { }
}

fn main startup std.start.Grants = {
  use std.clipboard
  var grants = startup
  var client = try clipboard.open (ref grants)
  assert clipboard.paste (ref client.clipboard) 1 0
  print "clipboard-slow: waiting before enumeration\n"
  delay 700ms
  var id = u64 0
  var count = 0
  loop {
    let packet = try recv client.clipboard.inbox
    let h = clipboard.header packet
    assert h.request == 1
    if h.op == clipboard.BEGIN then {
      id = h.offer
      assert id != 0 && load u16 packet clipboard.HEADER == 1
    } else if h.op == clipboard.FORMAT then {
      assert h.item == 0 && h.format == u16 count && h.offer == id
      assert packet.len == clipboard.HEADER + 3 && packet[clipboard.HEADER + 2] == byte (65 + count)
      count = count + 1
    } else {
      assert h.op == clipboard.PUBLISH && count == 32 && h.offer == id
      break
    }
  }
  for n in 0..2 {
    let fmt = u16 (n * 31)
    let read = clipboard.Head { op = clipboard.READ, request = u32 (n + 2), offer = id, format = fmt }
    assert clipboard.emit (ref client.clipboard) read ""
    delay 120ms
    var offset = 0
    loop {
      let packet = try recv client.clipboard.inbox
      let h = clipboard.header packet
      assert h.offer == id && h.request == read.request && h.item == 0 && h.format == fmt
      if h.op == clipboard.END_DATA then break
      assert h.op == clipboard.DATA
      for b in packet[clipboard.HEADER..packet.len] {
        assert b == clipboard_bulk.value offset fmt
        offset = offset + 1
      }
    }
    assert offset == clipboard_bulk.SIZE
  }
  print "clipboard-slow: all 32 formats and both byte streams matched\n"
}
