-- The provider is paused before this client starts. Publishing a new
-- value must retire the queued reads without waiting for it to run.
fn main = {
  var client = try std.clipboard.open ()
  assert std.clipboard.paste (ref client.clipboard) 1 0
  var id = u64 0
  loop {
    let packet = try recv client.clipboard.inbox
    let h = std.clipboard.header packet
    if h.op == std.clipboard.PUBLISH then {
      id = h.offer
      break
    }
  }
  for n in 0..9 {
    assert std.clipboard.emit (ref client.clipboard) std.clipboard.Head { op = std.clipboard.READ, request = u32 (10 + n), offer = id, format = 31 } ""
  }
  assert std.clipboard.publishtext (ref client.clipboard) 29 "replacement"
  var stale = u32 0
  var limited = false
  loop {
    let packet = try recv client.clipboard.inbox
    let h = std.clipboard.header packet
    assert h.op == std.clipboard.DONE
    if h.request == 29 then {
      assert packet[std.clipboard.HEADER] == std.clipboard.OK
      break
    }
    if h.request == 18 then {
      assert packet[std.clipboard.HEADER] == std.clipboard.LIMIT
      limited = true
    } else {
      assert h.request >= 10 && h.request < 18 && packet[std.clipboard.HEADER] == std.clipboard.STALE
      stale = stale | u32 1 << h.request - 10
    }
  }
  assert limited && stale == 255
  print "clipboard-replace: paused provider retired and replacement published\n"
}
