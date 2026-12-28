-- run: received 8 7 9
-- run: gift 4096 5
-- run: waited 3
-- run: selected 4 6
-- run: full
-- run: looped 11
-- run: large 5 8 8192
-- run: between cells false false false
-- run: closed
-- run: closed
-- A Packet is larger than one message between cells, so a channel of them
-- stays inside its cell and takes the whole record with its Memory. The
-- writer of a mailbox can only refuse one, and its reader waits for the end.
type Large = rec size int, bytes arr 8192 byte
type Held = rec gift opt cap Memory, bytes arr 8192 byte
type Named = rec name str, bytes arr 8192 byte

fn packet n int, first byte -> std.mailbox.Packet = {
  var p = std.mailbox.Packet { size = n }
  p.bytes[0] = first
  p.bytes[3999] = 9
  p
}
fn late tx wchan std.mailbox.Packet -> bool = {
  yield ()
  send tx (packet 3 0)
}

fn ask control ref wchan arr byte -> opt cap Mailbox = {
  let result, port = std.mailbox.offer control "a mailbox"
  assert result == 0
  port
}

fn between = {
  var control, input = channel arr byte 1
  let port = ask (ref control)
  let own = try port
  let tx, rx = std.mailbox.split std.mailbox.Packet own
  let sent = send tx std.mailbox.Packet { size = 1, gift = Some (try memcreate 4096) }
  let posted = std.mailbox.post tx (packet 2 2)
  select {
    send tx (packet 3 3) ok => print "between cells " sent " " posted " " ok "\n"
  }
  drop rx
  let next = ask (ref control)
  let _, large = std.mailbox.split Held (try next)
  let last = ask (ref control)
  let _, named = std.mailbox.split Named (try last)
  drop control
  drop input
  if let _ = recv large then panic "a record no message holds"
  print "closed\n"
  if let _ = recv named then panic "a record with a name no message holds"
  print "closed\n"
}

fn main = {
  let tx, rx = channel std.mailbox.Packet 1
  assert send tx (packet 8 7)
  var p = try recv rx
  print "received " p.size " " p.bytes[0] " " p.bytes[3999] "\n"
  if let _ = p.gift then panic "a gift nobody sent"

  let m = try memcreate 4096
  {
    let bytes = try map byte m
    bytes[17] = 5
  }
  assert send tx std.mailbox.Packet { size = 1, gift = Some m }
  var q = try recv rx
  if let g = q.gift then {
    let bytes = try map byte g
    print "gift " (memsize g) " " bytes[17] "\n"
  } else panic "the gift is lost"

  let task = spawn coro late (clone tx)
  let w = try recv rx
  print "waited " w.size "\n"
  assert try await task

  let r = packet 4 6
  select {
    send tx r ok => assert ok
    default => panic "the channel is full"
  }
  select {
    send tx (packet 1 1) _ => panic "the channel has room"
    default => {}
  }
  select {
    recv rx v => {
      let s = try v
      print "selected " s.size " " s.bytes[0] "\nfull\n"
    }
  }
  assert send tx (packet 11 1)
  drop tx
  for v in rx { print "looped " v.size "\n" }

  let big, input = channel Large 1
  var l = Large { size = 5 }
  l.bytes[8191] = 8
  select { send big l ok => assert ok }
  l.bytes[8191] = 1
  select {
    recv input v => {
      let s = try v
      print "large " s.size " " s.bytes[8191] " " s.bytes.len "\n"
    }
  }
  between ()
}
