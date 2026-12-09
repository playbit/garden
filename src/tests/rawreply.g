-- tests.rawreply: a raw message brings the place its answer goes to
-- (docs/lang.md 2, sendraw). The asker sends the bytes of a message as
-- a C peer writes it, with a channel's sending handle beside them. A
-- worker, a cell of this binary, takes the handle as the opt wchan
-- field of the message's type and answers on it; another hands each
-- ask on to it the same way, as a cell that vouches for its client
-- does.
--   ./run.sh incognito=1 _build/tests/rawreply.g.bin
-- run: rawreply: a sending handle went beside raw bytes, moved and as a clone, and a second cell handed it on

-- An answer: twice the ask's number, and how many asks came with no
-- place to answer so far.
type Answer = rec n int, bare int

-- What a worker receives: a number, and where its answer goes.
type Ask = rec n int, reply opt wchan Answer

-- The bytes the asker sends: an Ask as a C peer writes it, with the
-- slot's tag for a handle that sv carries (struct sys_cap_slot).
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

-- A local channel's handle, moved: the channel crosses at the send.
-- Then an ask with no handle and two clones of one, the giver's kept
-- and sent on by the asker itself. Then one through the cell that
-- hands it on.
fn main = {
  let direct, asks = channel Ask 4
  let through, vouched = channel Ask 4
  let _ = try spawn cell answerer asks
  let _ = try spawn cell vouch vouched (clone direct)
  let tx, rx = channel Answer
  try sendraw direct (encode AskBytes { n = 21, tag = 1 }) tx
  let first = try recv rx
  assert first.n == 42 && first.bare == 0
  try sendraw direct (encode AskBytes { n = 5 }) None
  let mine, answers = channel Answer 4
  try sendraw direct (encode AskBytes { n = 1, tag = 1 }) (clone mine)
  try sendraw direct (encode AskBytes { n = 2, tag = 1 }) (clone mine)
  try send mine Answer { 100, 1 }
  var sum = 0
  for _ in 0..3 {
    let a = try recv answers
    assert a.bare == 1
    sum = sum + a.n
  }
  assert sum == 106
  let far, back = channel Answer
  try sendraw through (encode AskBytes { n = 8, tag = 1 }) far
  let last = try recv back
  assert last.n == 16 && last.bare == 1
  print "rawreply: a sending handle went beside raw bytes, moved and as a clone, and a second cell handed it on\n"
  drop through
  drop direct
}
