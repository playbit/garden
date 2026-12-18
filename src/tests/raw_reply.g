-- tests.raw_reply: a raw message brings the place its answer goes to
-- (docs/lang.md 2, sendraw). The asker sends the bytes of a message as
-- a C peer writes it, with a channel's sending handle beside them. A
-- worker, a cell of this binary, takes the handle as the opt wchan
-- field of the message's type and answers on it; another hands each
-- ask on to it the same way, as a cell that vouches for its client
-- does. A handle given is the asker's no more: each channel is closed
-- once the cells that took its handles are done, which a receive to
-- its end shows. A handle given where nothing is sent is dropped: to
-- a cell that takes no message while its queue fills, and to one that
-- receives no more, before this cell knows that and after. A handle
-- kept where it is to be gone shows as a receive that never ends: Bedrock
-- or the runtime says that everything waits, and the run does not
-- print its line.
--   ./run.sh incognito=1 _build/tests/raw_reply.g.bin
-- run: raw_reply: a sending handle went beside raw bytes, moved and as a clone, and a second cell handed it on; each channel closed when the cells that took its handles were done; of 24 clones sent to a cell that took none meanwhile <n> went and were answered and <n> were refused, and two sent to a cell that receives no more were refused, each of them dropped

-- An answer: twice the ask's number, and how many asks came with no
-- place to answer so far.
type Answer = rec n int, bare int

-- What a worker receives: a number, and where its answer goes.
type Ask = rec n int, reply opt wchan Answer

-- The bytes the asker sends: an Ask as a C peer writes it, with the
-- slot's tag for a handle that Bedrock carries (struct sys_cap_slot).
type AskBytes = rec
  n int,
  tag byte,
  pad arr 7 byte,
  handle u64

-- Answers each ask on the handle it brought.
fn answerer asks rchan Ask = {
  var bare = 0
  for a in asks {
    var ask = a
    if let reply = ask.reply then try send reply Answer { ask.n * 2, bare } else bare = bare + 1
  }
}

-- Hands each ask on with the handle it brought, which arrived from
-- another cell and leaves whole.
fn vouch asks rchan Ask, next wchan Ask = {
  for a in asks {
    var ask = a
    if let reply = ask.reply then try sendraw next (encode AskBytes { n = ask.n, tag = 1 }) reply
  }
}

-- Takes no ask until a number comes on start, then answers each.
fn sleeper asks rchan Ask, start rchan int = {
  let _ = recv start
  for a in asks {
    var ask = a
    if let reply = ask.reply then try send reply Answer { 1, 0 }
  }
}

-- Receives no ask: it closes that side and says so.
fn quitter asks rchan Ask, left wchan int = {
  drop asks
  try send left 1
}

-- A malformed ask releases any attached writer. Acknowledging each
-- fault lets the same reader accept the next well-formed ask.
-- One byte short, an untagged writer at the right size, one byte long.
fn malformed = {
  let tx, input = channel Ask 1
  var rx = input
  assert std.mailbox.valid rx
  var bytes = arr 25 byte
  for n in 23..26 {
    let reply, closed = channel Answer
    bytes[8] = if n == 24 then 0 else 1
    try sendraw tx bytes[0..n] reply
    let bad = recv rx
    if bad then panic "accepted malformed ask"
    assert !std.mailbox.valid rx
    if let _ = recv closed then panic "unexpected answer"
  }
  try sendraw tx (encode AskBytes { tag = 1 }) None
  let missing = recv rx
  if missing then panic "accepted missing writer"
  assert !std.mailbox.valid rx
  try sendraw tx (encode AskBytes { n = 42 }) None
  let good = try recv rx
  assert good.n == 42
}

-- A local channel's handle, moved: the channel crosses at the send,
-- and is closed when the worker has answered. Then an ask with no
-- handle and two clones of one, the giver's kept and sent on by the
-- asker itself, then dropped. Then one through the cell that hands it
-- on. Then 24 clones to a cell that takes none until told: those its
-- queue has no room for are refused, and the channel closes after the
-- answers to the rest only if the refused ones were dropped. Then one
-- to a cell that closed its receiving side, refused by Bedrock and
-- dropped, and after a typed send has found that side closed, one
-- more, which the runtime refuses itself and drops.
fn main = {
  let direct, asks = channel Ask 4
  let through, vouched = channel Ask 4
  let _ = try spawn cell answerer asks
  let _ = try spawn cell vouch vouched (clone direct)
  let tx, rx = channel Answer
  try sendraw direct (encode AskBytes { n = 21, tag = 1 }) tx
  let first = try recv rx
  assert first.n == 42 && first.bare == 0
  if let _ = recv rx then panic "raw_reply: FAILED: an answer nobody sent\n"
  try sendraw direct (encode AskBytes { n = 5 }) None
  let mine, answers = channel Answer 4
  try sendraw direct (encode AskBytes { n = 1, tag = 1 }) (clone mine)
  try sendraw direct (encode AskBytes { n = 2, tag = 1 }) (clone mine)
  try send mine Answer { 100, 1 }
  drop mine
  var sum = 0
  var count = 0
  for a in answers {
    assert a.bare == 1
    sum = sum + a.n
    count = count + 1
  }
  assert sum == 106 && count == 3
  let far, back = channel Answer
  try sendraw through (encode AskBytes { n = 8, tag = 1 }) far
  let last = try recv back
  assert last.n == 16 && last.bare == 1
  if let _ = recv back then panic "raw_reply: FAILED: an answer nobody sent\n"
  let slow, held = channel Ask 1
  let start, started = channel int
  let _ = try spawn cell sleeper held started
  let many, replies = channel Answer 4
  var went = 0
  for _ in 0..24 {
    if sendraw slow (encode AskBytes { n = 1, tag = 1 }) (clone many) then went = went + 1
  }
  drop many
  try send start 1
  drop slow
  var answered = 0
  for a in replies { answered = answered + a.n }
  assert went < 24 && answered == went
  let closed, none = channel Ask 4
  let left, leaving = channel int
  let _ = try spawn cell quitter none left
  let _ = try recv leaving
  let late, never = channel Answer
  if sendraw closed (encode AskBytes { n = 1, tag = 1 }) late then panic "raw_reply: FAILED: a message was sent to a cell that receives no more\n"
  if let _ = recv never then panic "raw_reply: FAILED: an answer nobody sent\n"
  if send closed Ask { 1, None } then panic "raw_reply: FAILED: a message was sent to a cell that receives no more\n"
  let later, nothing = channel Answer
  if sendraw closed (encode AskBytes { n = 1, tag = 1 }) later then panic "raw_reply: FAILED: a message was sent to a cell that receives no more\n"
  if let _ = recv nothing then panic "raw_reply: FAILED: an answer nobody sent\n"
  malformed ()
  print "raw_reply: a sending handle went beside raw bytes, moved and as a clone, and a second cell handed it on; each channel closed when the cells that took its handles were done; of 24 clones sent to a cell that took none meanwhile " went " went and were answered and " (24 - went) " were refused, and two sent to a cell that receives no more were refused, each of them dropped\n"
  drop through
  drop direct
}
