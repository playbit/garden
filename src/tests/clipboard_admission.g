-- Clients started on an empty clipboard occupy normal admission slots.
-- Once the fixture provider is paused, the last client leaves eight
-- promise reads outstanding and waits for the harness to resume it.
fn main startup std.start.Grants = {
  use std.clipboard
  var grants = startup
  var client = try clipboard.open (ref grants)
  assert clipboard.paste (ref client.clipboard) 1 0
  let reply = try recv client.clipboard.inbox
  let initial = clipboard.header reply
  if initial.op == clipboard.DONE then {
    assert reply[clipboard.HEADER] == clipboard.GONE
    print "clipboard admission: connected\n"
    let _ = recv client.clipboard.inbox
    return
  }
  assert initial.op == clipboard.BEGIN
  loop {
    let packet = try recv client.clipboard.inbox
    if packet[0] == clipboard.PUBLISH then break
  }
  for i in 0..9 {
    let h = clipboard.Head { op = clipboard.READ, request = u32 (10 + i), offer = initial.offer, format = 1 }
    assert clipboard.emit (ref client.clipboard) h ""
  }
  let full = try recv client.clipboard.inbox
  assert (clipboard.header full).request == 18 && full[clipboard.HEADER] == clipboard.LIMIT
  print "clipboard admission: eight reads pending\n"
  for i in 0..8 {
    let gone = try recv client.clipboard.inbox
    assert (clipboard.header gone).request == u32 (10 + i) && gone[clipboard.HEADER] == clipboard.GONE
  }
  print "clipboard admission: reader received eight provider losses\n"
}
