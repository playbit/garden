-- run: select_recv: ok

-- The same drain before and after a buffered channel crosses a cell.
fn drain rx rchan arr byte = {
  for i in 0..2 {
    select {
      recv rx result => {
        let bytes = try result
        assert bytes.len == i
        if i == 1 then assert bytes[0] == 65
      }
      until (monotime () + 2sec) => panic "missed data"
    }
  }
  select {
    recv rx result => if let _ = result then panic "expected EOF"
    until (monotime () + 2sec) => panic "missed EOF"
  }
  select {
    recv rx result => if let _ = result then panic "EOF changed"
    default => panic "closed and drained"
  }
}

fn buffered tx wchan arr byte = {
  try send tx (copy "")
  try send tx (copy "A")
}

fn remote rx rchan arr byte, done wchan int = {
  drain rx
  try send done 1
}

-- The canceled select still waits. Its result cannot be a cancellation.
fn watch rx rchan int, done wchan int = {
  let value = select {
    recv rx r => if let v = r then v else -1
    until (monotime () + 2sec) => panic "missed wake"
  }
  try send done value
}

fn wake = {
  let tx, rx = channel int
  let report, done = channel int 2
  let task = spawn coro watch (clone rx) (clone report)
  let second = spawn coro watch rx report
  yield ()
  drop task
  yield ()
  try send tx 7
  drop tx
  assert try recv done == 7
  assert try recv done == -1
  try await second
}

fn order = {
  let tx, rx = channel int
  select {
    recv rx _ => panic "open"
    default => { }
  }
  drop tx
  let out, input = channel int 1
  try send out 42
  let now = monotime ()
  select {
    until now => { }
    recv rx _ => panic "late case"
  }
  select {
    recv rx _ => { }
    recv input _ => panic "lost order"
    until now => panic "late deadline"
  }
  select {
    recv input opt => assert try opt == 42
    recv rx _ => panic "lost data"
  }
  select {
    until None => panic "disabled"
    default => { }
  }
}

fn give tx wchan wchan int, reply wchan int = { try send tx reply }

-- The receiving case owns the writer. Its losing send drops another.
fn handles = {
  let queue, held = channel wchan int 1
  let ignored, unused = channel int
  try send queue ignored
  select { recv held _ => { } }
  if let _ = recv unused then panic "ignored writer leaked"
  let tx, rx = channel wchan int
  let reply, answer = channel int 1
  let _ = try spawn cell give tx reply
  let lost, check = channel int
  let offers, listener = channel wchan int
  select {
    send offers lost _ => panic "no taker"
    recv rx result => {
      let writer = try result
      try send writer 42
    }
    until (monotime () + 2sec) => panic "missed handle"
  }
  drop listener
  assert try recv answer == 42
  if let _ = recv answer then panic "writer leaked"
  if let _ = recv check then panic "offer leaked"
  select {
    recv rx result => if let _ = result then panic "extra writer"
    until (monotime () + 2sec) => panic "writer still open"
  }
}

-- The acknowledgement follows the last writer drop. No previous receive
-- has given Bedrock credit, so neither default nor an expired deadline can win.
fn finish tx wchan opt int, ready wchan bool = {
  try send tx None
  drop tx
  try send ready true
}

fn immediate = {
  let tx, rx = channel opt int 1
  let ready, ack = channel bool
  let _ = try spawn cell finish tx ready
  assert try recv ack
  select {
    recv rx r => if let _ = try r then panic "expected Some None"
    default => panic "missed buffered None"
  }
  select {
    recv rx r => if let _ = r then panic "expected EOF"
    until 0 => panic "missed immediate EOF"
  }
}

type Slots = rec
  out opt wchan opt wchan int,
  input opt rchan int,
  value opt wchan int,
  when opt MonoTime

fn skipped disabled opt wchan opt wchan int, last wchan int, observe rchan int = {
  select {
    send disabled (Some last) _ => panic "disabled"
    default => { }
  }
  select {
    recv observe _ => panic "skipped move dropped the last writer"
    default => { }
  }
}

fn optional = {
  var s = Slots { }
  let tx, rx = channel int
  skipped s.out tx (clone rx)
  if let _ = recv rx then panic "cleanup failed"
  let writer, reader = channel int
  var holder = Slots { value = Some writer }
  let original, check = channel int
  var calls = 0
  select {
    recv s.input _ => panic "disabled"
    send s.out holder.value _ => panic "disabled take"
    send s.out { panic "evaluated a disabled send" } _ => panic "disabled"
    send s.out {
      calls = calls + 1
      Some (clone original)
    } _ => panic "disabled clone"
    until s.when => panic "disabled deadline"
    default => { }
  }
  assert calls == 0
  drop original
  if let _ = recv check then panic "skipped clone leaked"
  let queue, inbox = channel opt wchan int 1
  s.out = Some queue
  select {
    send s.out holder.value ok => try ok
    default => panic "enabled"
  }
  if let _ = holder.value then panic "did not take"
  let received = try recv inbox
  drop received
  if let _ = recv reader then panic "received writer leaked"
  drop inbox
  let failed, closed = channel int
  select {
    send s.out (Some failed) ok => assert !ok
    default => panic "missed refusal"
  }
  if let _ = recv closed then panic "failed offer leaked"
  s.input = Some closed
  select {
    recv s.input eof => if let _ = eof then panic "expected EOF"
    default => panic "lost endpoint"
  }
  s.input = None
  s.when = Some (monotime () + 1ms)
  select {
    recv s.input _ => panic "retired"
    until s.when => { }
  }
}

-- Selection prepares enabled offers in order before choosing. Disabled
-- cases keep their positions across suspension and never run their values.
fn ordered = {
  let tx, rx = channel int 1
  try send tx 7
  var readers = buffer rchan int
  var writers = buffer wchan int
  push readers rx
  push writers tx
  var log = 0
  var s = Slots { }
  select {
    recv readers[{
      log = log * 10 + 1
      0
    }] value => assert try value == 7
    send s.out {
      log = 0
      None
    } _ => panic "disabled"
    send writers[{
      log = log * 10 + 2
      0
    }] {
      log = log * 10 + 3
      8
    } _ => panic "lost order"
    until {
      log = log * 10 + 4
      monotime ()
    } => panic "lost order"
  }
  assert log == 1234
  select {
    recv readers[0] _ => panic "losing offer committed"
    default => { }
  }
}

fn closeafter rx rchan int, start rchan int = {
  try recv start
  drop rx
}

fn parked tx wchan int, result wchan bool = {
  var s = Slots { }
  select {
    recv s.input _ => panic "disabled"
    send tx 42 ok => try send result ok
    until (monotime () + 2sec) => panic "missed close"
  }
}

fn closewhileparked remote bool = {
  let tx, rx = channel int
  let gate, start = channel int
  if remote then {
    let _ = try spawn cell closeafter rx start
    cancel tx gate
  } else {
    let closer = spawn coro closeafter rx start
    cancel tx gate
    try await closer
  }
}

fn cancel tx wchan int, gate wchan int = {
  let reply, answer = channel bool 1
  let task = spawn coro parked tx reply
  yield ()
  drop task
  yield ()
  select {
    recv answer _ => panic "cancellation completed send"
    default => { }
  }
  try send gate 1
  assert !try recv answer
}

-- The later operand leaves the function before any operation is tried.
fn abandon out opt wchan wchan int, gift wchan int = {
  select {
    send out gift _ => panic "sent"
    until { return } => panic "deadline"
  }
}

fn wrap out opt wchan opt arr byte, bytes arr byte = {
  select {
    send out bytes ok => try ok
    default => panic "missed send"
  }
}

type Gift = rec tx wchan int, label arr byte

-- Replacing the moved binding must not replace the prepared offer.
fn replace out opt wchan Gift, first wchan int, second wchan int = {
  var gift = Gift { first, copy "a" }
  select {
    send out gift ok => try ok
    until {
      gift = Gift { second, copy "b" }
      monotime ()
    } => panic "lost offer"
  }
}

fn offers = {
  let sendgift, gifts = channel Gift 1
  let first, original = channel int 1
  let second, replacement = channel int
  replace (Some sendgift) first second
  let sent = try recv gifts
  assert sent.label[0] == 97
  try send sent.tx 1
  assert try recv original == 1
  if let _ = recv replacement then panic "unexpected data"
  let out, input = channel wchan int 1
  let gift, check = channel int
  abandon (Some out) gift
  if let _ = recv check then panic "abandoned offer leaked"
  drop input
  let tx, rx = channel opt arr byte 1
  wrap (Some tx) (copy "abc")
  let result = recv rx
  let bytes = try try result
  assert bytes.len == 3 && bytes[2] == 99
}

fn main = {
  offers ()
  ordered ()
  closewhileparked false
  closewhileparked true
  optional ()
  order ()
  wake ()
  let tx, rx = channel arr byte 2
  buffered tx
  drain rx
  let out, input = channel arr byte 2
  try send out (copy "")
  try send out (copy "A")
  let sent, done = channel int 1
  let _ = try spawn cell remote input sent
  drop out
  assert try recv done == 1
  let writer, reader = channel arr byte 2
  let _ = try spawn cell buffered writer
  drain reader
  handles ()
  immediate ()
  print "select_recv: ok\n"
}
