-- run: slice_msg: local, cross-cell and reply channels preserved both strings and five i32s
-- run: slice_msg: malformed offset dropped before the next valid reply
-- run: slice_msg: 4000 bytes round-tripped, 4001 rejected

-- A12c. The first packet is queued before the reader moves to another cell.
-- The child replies from the same binary and injects malformed wire bytes.
type Packet = rec label str, text str, words slice i32

type Small = rec text str
type Route = rec note Small, reply wchan Packet

fn checktext got str, want str = {
  assert got.len == want.len
  for i in 0..want.len { assert got[i] == want[i] }
}

fn present p Packet -> opt Packet = Some p

fn first p Packet = {
  checktext p.label "one"
  checktext p.text "the first long string"
  assert p.words.len == 5
  assert p.words[4] == 12345
}

fn second p Packet = {
  checktext p.label "two"
  checktext p.text "another long string"
  assert p.words.len == 0
}

fn worker inbox rchan Packet, reply wchan Packet, routes rchan Route = {
  let saved = recv inbox
  let next = try recv inbox
  second next
  if let p = saved then {
    first p
    try send reply p
  } else panic "missing first packet"
  var bad = encode next
  bad[16] = 255
  if let _ = decode Packet bad then panic "accepted bad offset"
  try sendraw reply bad None
  try send reply next
  let full = try recv inbox
  assert full.text.len == 3952
  assert full.text[3951] == 231
  for route in routes {
    checktext route.note.text "return the full packet"
    try send route.reply full
  }
}

-- 48 fixed bytes, 21 text bytes, 3 alignment bytes, five i32s.
fn main = {
  var words = arr 5 i32
  words[4] = 12345
  var p = Packet { label = "one", text = "this replaced string must not travel", words = words }
  p.text = "the first long string"
  let bytes = encode p
  assert bytes.len == 92
  let decoded = try decode Packet bytes
  let again = try present decoded
  first again
  let sendq, inbox = channel Packet 4
  try send sendq p
  let local = try recv inbox
  let borrow = local.text
  select { send sendq Packet { label = "two", text = "another long string" } ok => try ok }
  let _, other = channel Small
  select {
    recv inbox v => second (try v)
    recv other _ => panic "unexpected packet"
  }
  try send sendq p
  select {
    recv other _ => panic "unexpected packet or close"
    recv inbox v => first (try v)
  }
  first local
  checktext borrow "the first long string"
  try send sendq p
  let reply, results = channel Packet 4
  let route, routes = channel Route 1
  let _ = try spawn cell worker inbox reply routes
  try send sendq Packet { label = "two", text = "another long string" }
  let saved = try recv results
  let next = try recv results
  second next
  first saved
  print "slice_msg: local, cross-cell and reply channels preserved both strings and five i32s\n"
  print "slice_msg: malformed offset dropped before the next valid reply\n"
  var data = buffer byte
  for i in 0..3952 { push data (byte (i % 248)) }
  data[3951] = 231
  let full = Packet { text = data }
  let wire = encode full
  assert wire.len == 4000
  try send sendq full
  let response, answer = channel Packet 1
  try send route Route { note = Small { text = "return the full packet" }, reply = response }
  drop route
  let back = try recv answer
  if let _ = recv results then panic "unexpected reply after worker exit"
  assert back.text.len == 3952 && back.text[3951] == 231
  var excess = buffer byte
  for b in wire { push excess b }
  push excess 0
  excess[24] = excess[24] + 1
  if let _ = decode Packet excess then panic "accepted 4001 bytes"
  print "slice_msg: 4000 bytes round-tripped, 4001 rejected\n"
}
