-- The driver can pause one reader of a large offer while a second reads it.
fn delay ms int = {
  let until = clock () + ms * 1000000
  while clock () < until { }
}

fn main = {
  var client = try std.clipboard.open ()
  assert std.clipboard.paste (ref client.clipboard) 1 0
  print "clipboard-slow: waiting before enumeration\n"
  delay 700
  var id = u64 0
  var count = 0
  loop {
    let packet = try recv client.clipboard.inbox
    let h = std.clipboard.header packet
    assert h.request == 1
    if h.op == std.clipboard.BEGIN then {
      id = h.offer
      assert id != 0 && load u16 packet std.clipboard.HEADER == 1
    } else if h.op == std.clipboard.FORMAT then {
      assert h.item == 0 && h.format == u16 count && h.offer == id
      assert packet.len == std.clipboard.HEADER + 3 && packet[std.clipboard.HEADER + 2] == byte (65 + count)
      count = count + 1
    } else {
      assert h.op == std.clipboard.PUBLISH && count == 32 && h.offer == id
      break
    }
  }
  for n in 0..2 {
    let fmt = u16 (n * 31)
    let read = std.clipboard.Head { op = std.clipboard.READ, request = u32 (n + 2), offer = id, format = fmt }
    assert std.clipboard.emit (ref client.clipboard) read ""
    delay 120
    var offset = 0
    loop {
      let packet = try recv client.clipboard.inbox
      let h = std.clipboard.header packet
      assert h.offer == id && h.request == read.request && h.item == 0 && h.format == fmt
      if h.op == std.clipboard.END_DATA then break
      assert h.op == std.clipboard.DATA
      for b in packet[std.clipboard.HEADER..packet.len] {
        assert b == clipboardbulk.value offset fmt
        offset = offset + 1
      }
    }
    assert offset == clipboardbulk.SIZE
  }
  print "clipboard-slow: all 32 formats and both byte streams matched\n"
}
