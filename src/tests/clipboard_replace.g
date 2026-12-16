-- The provider is paused before this client starts. Publishing a new
-- value must retire the queued reads without waiting for it to run.
fn main startup std.start.Grants = {
  use std.clipboard
  var grants = startup
  var client = try clipboard.open (ref grants)
  assert clipboard.paste (ref client.clipboard) 1 0
  var id = u64 0
  loop {
    let packet = try recv client.clipboard.inbox
    let h = clipboard.header packet
    if h.op == clipboard.PUBLISH then {
      id = h.offer
      break
    }
  }
  for n in 0..9 {
    assert clipboard.emit (ref client.clipboard) { op = clipboard.READ, request = u32 (10 + n), offer = id, format = 31 } ""
  }
  assert clipboard.publishtext (ref client.clipboard) 29 "replacement"
  var stale = u32 0
  var limited = false
  loop {
    let packet = try recv client.clipboard.inbox
    let h = clipboard.header packet
    assert h.op == clipboard.DONE
    if h.request == 29 then {
      assert packet[clipboard.HEADER] == clipboard.OK
      break
    }
    if h.request == 18 then {
      assert packet[clipboard.HEADER] == clipboard.LIMIT
      limited = true
    } else {
      assert h.request >= 10 && h.request < 18 && packet[clipboard.HEADER] == clipboard.STALE
      stale = stale | u32 1 << h.request - 10
    }
  }
  assert limited && stale == 255
  print "clipboard-replace: paused provider retired and replacement published\n"
}
