fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.packets startup
  var stream = rx
  assert std.mailbox.valid stream
  try sendraw tx (encode counted.Header { 1, 0 }) None
  try sendraw tx (encode (u32 9)) None
  var reply = try recv stream
  assert reply.size == 2 && reply.bytes[0] == 111 && reply.bytes[1] == 107 && reply.bytes[2] == 0
  let grant = reply.gift
  let memory = try grant
  assert memsize memory == 4096
  try sendraw tx (encode counted.Header { 9, 42 }) None
}
