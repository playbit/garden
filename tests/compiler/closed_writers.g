-- A task waits in send on a global writer to another cell, and another task
-- closes that writer. Bedrock has the message, so the send completes when the
-- cell takes it. Until then every task waits, and that is no deadlock.
-- Native G only: C reports one.
type Ask = rec n int, reply wchan int

global word_out opt wchan int
global ask_out opt wchan Ask
global other_out opt wchan arr byte

fn main = {
  for reused in 0..2 {
    word (reused == 1)
    ask (reused == 1)
  }
  print "closed writers: ok\n"
}

-- The place of the closed writer stays empty, or another channel takes it.
fn reuse = {
  let out, _ = channel arr byte 1
  other_out = Some out
}

fn word reused bool = {
  let out, input = channel int
  let peer = try spawn cell take_word input
  word_out = Some out
  let sent = spawn coro send_word
  yield ()
  yield ()
  word_out = None
  if reused then reuse ()
  assert try await sent
  assert try await peer == 0
}
fn send_word -> bool = send (try word_out) 7
fn take_word input rchan int = {
  select { until (monotime () + 20ms) => { } }
  assert try recv input == 7
}

fn ask reused bool = {
  let back, answer = channel int 1
  let out, input = channel Ask
  let peer = try spawn cell take_ask input
  ask_out = Some out
  let sent = spawn coro send_ask back
  yield ()
  yield ()
  ask_out = None
  if reused then reuse ()
  assert try await sent
  assert try recv answer == 9
  assert try await peer == 0
}
fn send_ask back wchan int -> bool = send (try ask_out) Ask { 7, back }
fn take_ask input rchan Ask = {
  select { until (monotime () + 20ms) => { } }
  let v = try recv input
  assert v.n == 7
  try send v.reply 9
}
