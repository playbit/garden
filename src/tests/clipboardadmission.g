-- Clients started on an empty clipboard occupy normal admission slots.
-- Once the fixture provider is paused, the last client leaves eight
-- promise reads outstanding and waits for the harness to resume it.
fn main = {
  var client = try std.clipboard.open ()
  assert std.clipboard.paste (ref client.clipboard) 1 0
  let reply = try recv client.clipboard.inbox
  let initial = std.clipboard.header reply
  if initial.op == std.clipboard.DONE then {
    assert reply[std.clipboard.HEADER] == std.clipboard.GONE
    print "clipboard admission: connected\n"
    let closed = recv client.clipboard.inbox
    return
  }
  assert initial.op == std.clipboard.BEGIN
  loop {
    let packet = try recv client.clipboard.inbox
    if packet[0] == std.clipboard.PUBLISH then break
  }
  for i in 0..9 {
    let h = std.clipboard.Head { op = std.clipboard.READ, request = u32 (10 + i), offer = initial.offer, format = 1 }
    assert std.clipboard.emit (ref client.clipboard) h ""
  }
  let full = try recv client.clipboard.inbox
  assert (std.clipboard.header full).request == 18 && full[std.clipboard.HEADER] == std.clipboard.LIMIT
  print "clipboard admission: eight reads pending\n"
  for i in 0..8 {
    let gone = try recv client.clipboard.inbox
    assert (std.clipboard.header gone).request == u32 (10 + i) && gone[std.clipboard.HEADER] == std.clipboard.GONE
  }
  print "clipboard admission: reader received eight provider losses\n"
}
