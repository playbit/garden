type Request = rec value int, report wchan int, resume rchan int

-- The helper drops the last reader before its caller replies.
fn take input rchan Request -> Request = try recv input

fn worker input rchan Request = {
  let request = take input
  try send request.report (request.value + 1)
  assert try recv request.resume == 7
}

type Return = rec name str, destination wchan int
type Alias = rec reply Return, text str
type Reverse = rec name str, source rchan int
type Wrong = rec reply Reverse, text str

fn main = {
  for i in 0..3 {
    let tx, input = channel Request 1
    let report, answer = channel int
    let resume, gate = channel int
    try send tx Request { 41, report, gate }
    if i == 0 then {
      let t = spawn coro worker input
      assert try recv answer == 42
      try send resume 7
      try await t
    } else {
      let child = if i == 1 then try spawn cell worker input else try spawn prog worker input
      assert try recv answer == 42
      let w, _ = channel int
      let _, r = channel int
      assert !send tx Request { 0, w, r }
      select {
        await child _ => panic "early exit"
        default => { }
      }
      try send resume 7
      assert try await child == 0
    }
  }
  let sendto, result = channel int
  let code = encode (prog entry_note.main)
  let wrong = try decode prog Wrong code
  let check, end = channel int
  if let _ = spawn prog wrong Wrong { Reverse { "ready", end }, "body" } then panic "nested direction"
  assert !send check 0
  let target = try decode prog Alias code
  let note = Alias { Return { "ready", sendto }, "a longer message for the receiver" }
  let receiver = try spawn prog target note
  assert try recv result == 42
  assert try await receiver == 0
  if let _ = recv result then panic "extra writer"
  let bytes = try spawn prog entry_bytes.main (encode (int 42))
  assert try await bytes == 0
  let excess = arr 4001 byte
  if let _ = spawn prog entry_bytes.main (encode excess) then panic "oversized argument"
  let writer, remaining = channel int
  let oversized = Alias { Return { "ready", writer }, excess[0..4001] }
  if let _ = spawn prog target oversized then panic "oversized slice tail"
  if let _ = recv remaining then panic "refused argument retained"
  let queue, input = channel Request 1
  let report, answer = channel int
  let resume, gate = channel int
  try send queue Request { 41, report, gate }
  let child = try spawn prog worker input
  assert try recv answer == 42
  drop child
  if let _ = recv answer then panic "canceled worker"
  assert !send resume 7
  let empty = try decode prog0 (encode (prog entry_empty.main))
  let quiet = try spawn prog empty ()
  assert try await quiet == 0
  print "entry: three workers and empty entry passed\n"
}
