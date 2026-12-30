-- run: closed readers: flag ask end text bytes numbers tail next packet
-- The reader of a select is a global. After the select has taken a message
-- and before its arm runs, another task closes that reader, puts another in
-- its place or moves it to another cell. The arm still gets the message, from
-- another cell or from the task that closes the reader. A reader closed while
-- the select waits gives None, also when another channel has its place. That
-- channel then gets its own messages.
type Ask = rec n int, reply wchan int
type Text = rec text str, n int
type Flat = rec n int
type Wide = rec all arr 40 int
type Tail = rec n int, rest arr byte

const CLOSE int = 0
const REPLACE int = 1
const MOVE int = 2

fn main = {
  print "closed readers:"
  for how in 0..3 { flag_far how }
  for how in 0..2 { flag_near how }
  for far in 0..2 { flag_gone far }
  print " flag"
  for how in 0..3 { ask_far how }
  for how in 0..2 { ask_near how }
  for far in 0..2 { ask_gone far }
  print " ask"
  for how in 0..3 { end_far how }
  for how in 0..2 { end_near how }
  for far in 0..2 { end_gone far }
  print " end"
  for how in 0..3 { text_far how }
  for how in 0..2 { text_near how }
  for far in 0..2 { text_gone far }
  print " text"
  for how in 0..3 { bytes_far how }
  for how in 0..2 { bytes_near how }
  for far in 0..2 { bytes_gone far }
  print " bytes"
  for how in 0..3 { numbers_far how }
  for how in 0..2 { numbers_near how }
  for far in 0..2 { numbers_gone far }
  print " numbers"
  tail_gone ()
  print " tail"
  ask_next ()
  flat_next ()
  print " next"
  for how in 0..2 { packet_near how }
  packet_far ()
  packet_gone ()
  print " packet\n"
}

-- Another cell sends the message on. The word on tell says that it is
-- there, so the select finds it. The reader may follow.
fn relay input rchan T, out wchan T, tell wchan int, given rchan rchan T = {
  try send out (try recv input)
  try send tell 1
  if let _ = recv given then try send tell 2
}

-- It takes the place of a reader that is gone.
global other_in opt rchan Wide

-- Another cell keeps the sending end of a quiet channel.
fn hold out wchan T, stop rchan int = { for _ in stop { } }

global flag_in opt rchan bool
fn flag_close how int, give wchan rchan bool = {
  if how == MOVE then {
    let mine = clone (try flag_in)
    flag_in = None
    try send give mine
  } else {
    let _, spare = channel bool
    flag_in = if how == REPLACE then Some spare else None
  }
}
fn flag_take = select {
  recv flag_in message => {
    let v = try message
    assert v
  }
  until (monotime () + 60sec) => panic "no message"
}
fn flag_far how int = {
  let first, ahead = channel bool 1
  let out, input = channel bool 1
  let tell, told = channel int 1
  let give, given = channel rchan bool 1
  let peer = try spawn cell relay ahead out tell given
  try send first true
  flag_in = Some input
  assert try recv told == 1
  let other = spawn coro flag_close how give
  flag_take ()
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn flag_gone far int = {
  let out, input = channel bool 1
  flag_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    flag_wait None
    drop stop
    assert try await peer == 0
  } else flag_wait (Some out)
}
fn flag_wait out opt wchan bool = {
  let wake, woken = channel int
  let other = spawn coro flag_leave out wake
  select {
    recv flag_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn flag_leave out opt wchan bool, wake wchan int = {
  yield ()
  flag_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn flag_near how int = {
  let out, input = channel bool 1
  flag_in = Some input
  let other = spawn coro flag_send out how
  flag_take ()
  try await other
}
fn flag_send out wchan bool, how int = {
  try send out true
  let give, _ = channel rchan bool
  flag_close how give
}

global ask_in opt rchan Ask
fn ask_close how int, give wchan rchan Ask = {
  if how == MOVE then {
    let mine = clone (try ask_in)
    ask_in = None
    try send give mine
  } else {
    let _, spare = channel Ask
    ask_in = if how == REPLACE then Some spare else None
  }
}
fn ask_take answer rchan int = select {
  recv ask_in message => {
    let v = try message
    assert v.n == 7
    try send v.reply 9
    assert try recv answer == 9
  }
  until (monotime () + 60sec) => panic "no message"
}
fn ask_far how int = {
  let back, answer = channel int 1
  let first, ahead = channel Ask 1
  let out, input = channel Ask 1
  let tell, told = channel int 1
  let give, given = channel rchan Ask 1
  let peer = try spawn cell relay ahead out tell given
  try send first (Ask { 7, back })
  ask_in = Some input
  assert try recv told == 1
  let other = spawn coro ask_close how give
  ask_take answer
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn ask_gone far int = {
  let out, input = channel Ask 1
  ask_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    ask_wait None
    drop stop
    assert try await peer == 0
  } else ask_wait (Some out)
}
fn ask_wait out opt wchan Ask = {
  let wake, woken = channel int
  let other = spawn coro ask_leave out wake
  select {
    recv ask_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn ask_leave out opt wchan Ask, wake wchan int = {
  yield ()
  ask_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn ask_near how int = {
  let back, answer = channel int 1
  let out, input = channel Ask 1
  ask_in = Some input
  let other = spawn coro ask_send out back how
  ask_take answer
  try await other
}
fn ask_send out wchan Ask, back wchan int, how int = {
  try send out (Ask { 7, back })
  let give, _ = channel rchan Ask
  ask_close how give
}

global end_in opt rchan wchan int
fn end_close how int, give wchan rchan wchan int = {
  if how == MOVE then {
    let mine = clone (try end_in)
    end_in = None
    try send give mine
  } else {
    let _, spare = channel wchan int
    end_in = if how == REPLACE then Some spare else None
  }
}
fn end_take answer rchan int = select {
  recv end_in message => {
    let v = try message
    try send v 9
    assert try recv answer == 9
  }
  until (monotime () + 60sec) => panic "no message"
}
fn end_far how int = {
  let back, answer = channel int 1
  let first, ahead = channel wchan int 1
  let out, input = channel wchan int 1
  let tell, told = channel int 1
  let give, given = channel rchan wchan int 1
  let peer = try spawn cell relay ahead out tell given
  try send first back
  end_in = Some input
  assert try recv told == 1
  let other = spawn coro end_close how give
  end_take answer
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn end_gone far int = {
  let out, input = channel wchan int 1
  end_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    end_wait None
    drop stop
    assert try await peer == 0
  } else end_wait (Some out)
}
fn end_wait out opt wchan wchan int = {
  let wake, woken = channel int
  let other = spawn coro end_leave out wake
  select {
    recv end_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn end_leave out opt wchan wchan int, wake wchan int = {
  yield ()
  end_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn end_near how int = {
  let back, answer = channel int 1
  let out, input = channel wchan int 1
  end_in = Some input
  let other = spawn coro end_send out back how
  end_take answer
  try await other
}
fn end_send out wchan wchan int, back wchan int, how int = {
  try send out back
  let give, _ = channel rchan wchan int
  end_close how give
}

global text_in opt rchan Text
fn text_close how int, give wchan rchan Text = {
  if how == MOVE then {
    let mine = clone (try text_in)
    text_in = None
    try send give mine
  } else {
    let _, spare = channel Text
    text_in = if how == REPLACE then Some spare else None
  }
}
fn text_take = select {
  recv text_in message => {
    let v = try message
    assert v.text.len == 6 && v.text[5] == 116 && v.n == 7
  }
  until (monotime () + 60sec) => panic "no message"
}
fn text_far how int = {
  let first, ahead = channel Text 1
  let out, input = channel Text 1
  let tell, told = channel int 1
  let give, given = channel rchan Text 1
  let peer = try spawn cell relay ahead out tell given
  try send first (Text { "a text", 7 })
  text_in = Some input
  assert try recv told == 1
  let other = spawn coro text_close how give
  text_take ()
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn text_gone far int = {
  let out, input = channel Text 1
  text_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    text_wait None
    drop stop
    assert try await peer == 0
  } else text_wait (Some out)
}
fn text_wait out opt wchan Text = {
  let wake, woken = channel int
  let other = spawn coro text_leave out wake
  select {
    recv text_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn text_leave out opt wchan Text, wake wchan int = {
  yield ()
  text_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn text_near how int = {
  let out, input = channel Text 1
  text_in = Some input
  let other = spawn coro text_send out how
  text_take ()
  try await other
}
fn text_send out wchan Text, how int = {
  try send out (Text { "a text", 7 })
  let give, _ = channel rchan Text
  text_close how give
}

global bytes_in opt rchan arr byte
fn bytes_close how int, give wchan rchan arr byte = {
  if how == MOVE then {
    let mine = clone (try bytes_in)
    bytes_in = None
    try send give mine
  } else {
    let _, spare = channel arr byte
    bytes_in = if how == REPLACE then Some spare else None
  }
}
fn bytes_take = select {
  recv bytes_in message => {
    let v = try message
    assert v.len == 5 && v[4] == 115
  }
  until (monotime () + 60sec) => panic "no message"
}
fn bytes_far how int = {
  let first, ahead = channel arr byte 1
  let out, input = channel arr byte 1
  let tell, told = channel int 1
  let give, given = channel rchan arr byte 1
  let peer = try spawn cell relay ahead out tell given
  try send first (copy "bytes")
  bytes_in = Some input
  assert try recv told == 1
  let other = spawn coro bytes_close how give
  bytes_take ()
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn bytes_gone far int = {
  let out, input = channel arr byte 1
  bytes_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    bytes_wait None
    drop stop
    assert try await peer == 0
  } else bytes_wait (Some out)
}
fn bytes_wait out opt wchan arr byte = {
  let wake, woken = channel int
  let other = spawn coro bytes_leave out wake
  select {
    recv bytes_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn bytes_leave out opt wchan arr byte, wake wchan int = {
  yield ()
  bytes_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn bytes_near how int = {
  let out, input = channel arr byte 1
  bytes_in = Some input
  let other = spawn coro bytes_send out how
  bytes_take ()
  try await other
}
fn bytes_send out wchan arr byte, how int = {
  try send out (copy "bytes")
  let give, _ = channel rchan arr byte
  bytes_close how give
}

global numbers_in opt rchan arr int
fn numbers_close how int, give wchan rchan arr int = {
  if how == MOVE then {
    let mine = clone (try numbers_in)
    numbers_in = None
    try send give mine
  } else {
    let _, spare = channel arr int
    numbers_in = if how == REPLACE then Some spare else None
  }
}
fn numbers_take = select {
  recv numbers_in message => {
    let v = try message
    assert v.len == 3 && v[2] == 9
  }
  until (monotime () + 60sec) => panic "no message"
}
fn numbers_far how int = {
  let first, ahead = channel arr int 1
  let out, input = channel arr int 1
  let tell, told = channel int 1
  let give, given = channel rchan arr int 1
  let peer = try spawn cell relay ahead out tell given
  try send first (copy (three ())[0..3])
  numbers_in = Some input
  assert try recv told == 1
  let other = spawn coro numbers_close how give
  numbers_take ()
  try await other
  if how == MOVE then assert try recv told == 2
  assert try await peer == 0
}
fn numbers_gone far int = {
  let out, input = channel arr int 1
  numbers_in = Some input
  if far == 1 then {
    let stop, stopped = channel int
    let peer = try spawn cell hold out stopped
    numbers_wait None
    drop stop
    assert try await peer == 0
  } else numbers_wait (Some out)
}
fn numbers_wait out opt wchan arr int = {
  let wake, woken = channel int
  let other = spawn coro numbers_leave out wake
  select {
    recv numbers_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn numbers_leave out opt wchan arr int, wake wchan int = {
  yield ()
  numbers_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn numbers_near how int = {
  let out, input = channel arr int 1
  numbers_in = Some input
  let other = spawn coro numbers_send out how
  numbers_take ()
  try await other
}
fn numbers_send out wchan arr int, how int = {
  try send out (copy (three ())[0..3])
  let give, _ = channel rchan arr int
  numbers_close how give
}
fn three -> arr 3 int = {
  var some = arr 3 int
  some[2] = 9
  some
}

-- A record that ends in an array stays within its cell.
global tail_in opt rchan Tail
fn tail_gone = {
  let out, input = channel Tail 1
  tail_in = Some input
  tail_wait (Some out)
}
fn tail_wait out opt wchan Tail = {
  let wake, woken = channel int
  let other = spawn coro tail_leave out wake
  select {
    recv tail_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn tail_leave out opt wchan Tail, wake wchan int = {
  yield ()
  tail_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}

-- The channel in the place of the closed reader comes from another cell, and
-- its first message arrives while the select still waits.
fn ask_next = {
  let out, input = channel Ask 1
  let stop, stopped = channel int
  let peer = try spawn cell hold out stopped
  let done, finished = channel int 1
  let back, answer = channel int 1
  ask_in = Some input
  let other = spawn coro ask_follow back done
  select {
    recv ask_in message => if let _ = message then panic "a message from nowhere"
    recv finished _ => { }
  }
  try await other
  assert try recv answer == 9
  drop stop
  assert try await peer == 0
}
fn ask_follow back wchan int, done wchan int = {
  let tell, told = channel int 1
  yield ()
  ask_in = None
  let out, input = channel Ask 1
  let peer = try spawn cell ask_send_on out back tell
  assert try recv told == 1
  select {
    recv input message => {
      let v = try message
      assert v.n == 7
      try send v.reply 9
    }
    until (monotime () + 60sec) => panic "the message is lost"
  }
  assert try await peer == 0
  try send done 1
}
fn ask_send_on out wchan Ask, back wchan int, tell wchan int = {
  try send out (Ask { 7, back })
  try send tell 1
}

global flat_in opt rchan Flat
fn flat_next = {
  let out, input = channel Flat 1
  let stop, stopped = channel int
  let peer = try spawn cell hold out stopped
  let done, finished = channel int 1
  flat_in = Some input
  let other = spawn coro flat_follow done
  select {
    recv flat_in message => if let _ = message then panic "a message from nowhere"
    recv finished _ => { }
  }
  try await other
  drop stop
  assert try await peer == 0
}
fn flat_follow done wchan int = {
  let tell, told = channel int 1
  yield ()
  flat_in = None
  let out, input = channel Flat 1
  let peer = try spawn cell flat_send_on out tell
  assert try recv told == 1
  select {
    recv input message => {
      let v = try message
      assert v.n == 7
    }
    until (monotime () + 60sec) => panic "the message is lost"
  }
  assert try await peer == 0
  try send done 1
}
fn flat_send_on out wchan Flat, tell wchan int = {
  try send out (Flat { 7 })
  try send tell 1
}

global packet_in opt rchan std.mailbox.Packet
fn packet_close how int = {
  let _, spare = channel std.mailbox.Packet
  packet_in = if how == REPLACE then Some spare else None
}
fn packet_take = select {
  recv packet_in message => {
    var v = try message
    assert v.size == 11 && memsize (try v.gift) == 4096
  }
  until (monotime () + 60sec) => panic "no message"
}
fn packet_gone = {
  let out, input = channel std.mailbox.Packet 1
  packet_in = Some input
  packet_wait (Some out)
}
fn packet_wait out opt wchan std.mailbox.Packet = {
  let wake, woken = channel int
  let other = spawn coro packet_leave out wake
  select {
    recv packet_in message => if let _ = message then panic "a message from nowhere"
    recv woken _ => panic "the closed reader did not end"
    until (monotime () + 60sec) => panic "the select did not look again"
  }
  try await other
}
fn packet_leave out opt wchan std.mailbox.Packet, wake wchan int = {
  yield ()
  packet_in = None
  drop out
  let _, spare = channel Wide 1
  other_in = Some spare
  drop wake
}
fn packet_near how int = {
  let out, input = channel std.mailbox.Packet 1
  packet_in = Some input
  let other = spawn coro packet_send out how
  packet_take ()
  try await other
}
fn packet_send out wchan std.mailbox.Packet, how int = {
  try send out (std.mailbox.Packet { size = 11, gift = Some (try memcreate 4096) })
  packet_close how
}

-- A port between two tasks of this cell, whose messages pass Bedrock.
type Offer = rec zero arr 2 u64, port opt cap Mailbox
type Port = rec tx opt wchan arr byte

fn packet_far = {
  let through, port = channel Port 1
  let offers, taken = channel Offer 1
  var slot = arr 2 u64
  slot[0] = 1
  assert sendraw through (encode slot) offers
  var way = try recv port
  let first = way.tx
  var control = try first
  var head = arr 4 u64
  head[2] = 1
  let code, kept = std.mailbox.offer control (encode head)
  assert code == 0
  var offer = try recv taken
  let given = offer.port
  let tx, rx = std.mailbox.packets (try kept)
  drop tx
  packet_in = Some rx
  let tell, told = channel int 1
  let peer = spawn coro packet_raw (try given) tell
  assert try recv told == 1
  let other = spawn coro packet_close CLOSE
  packet_take ()
  try await other
  try await peer
}
fn packet_raw port cap Mailbox, tell wchan int = {
  let tx, rx = std.mailbox.split arr byte port
  drop rx
  let bytes = arr 11 byte
  try sendraw tx bytes[0..11] (Some (try memcreate 4096))
  try send tell 1
}
