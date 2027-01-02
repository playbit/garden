-- run: many_sends: one Channel: 1000 of 1000, sum 499500
-- run: many_sends: a Channel each: 1000 of 1000, sum 499500
-- run: many_sends: the last one first: 1000 of 1000, sum 499500
-- run: many_sends: a reader that only polls: 1000 of 1000, sum 499500
-- More coroutines send to another cell at once than Bedrock holds sends for
-- (docs/mailbox.md, "Sending: depth, pending sends, TAKEN"). The others wait
-- in this cell, whichever order the reader takes them in. A reader that only
-- polls never tells Bedrock that it is ready for a message, so nothing but the
-- end of another send can wake those.

const SENDERS int = 1000
const FORWARD int = 0
const REVERSE int = 1
const POLL int = 2

fn shared gate rchan int, done wchan int, all rchan int = {
  let _ = recv gate
  var sum = 0
  for v in all { sum = sum + v }
  try send done sum
}

fn apart gate rchan int, done wchan int, all rchan rchan int, how int = {
  var ends = buffer rchan int
  for r in all { push ends r }
  let _ = recv gate
  var sum = 0
  if how == POLL then {
    var got = buffer bool
    for _ in 0..ends.len { push got false }
    var left = ends.len
    while left > 0 {
      for i in 0..ends.len {
        if !got[i] then select {
          recv ends[i] v => {
            sum = sum + try v
            got[i] = true
            left = left - 1
          }
          default => { }
        }
      }
    }
  } else for i in 0..ends.len {
    sum = sum + try recv ends[if how == REVERSE then ends.len - 1 - i else i]
  }
  try send done sum
}

fn one tx wchan int, i int -> int = { if send tx i then 1 else 0 }

fn report what str, sent int, sum int = {
  print "many_sends: " what ": " sent " of " SENDERS ", sum " sum "\n"
}

fn together = {
  let open, gate = channel int
  let done, result = channel int
  let tx, rx = channel int
  let _ = try spawn cell shared gate done rx
  var tasks = buffer task int
  for i in 0..SENDERS { push tasks (spawn coro one (clone tx) i) }
  drop tx
  yield ()
  try send open 1
  let sum = try recv result
  var sent = 0
  for i in 0..SENDERS { sent = sent + try await tasks[i] }
  report "one Channel" sent sum
}

fn each what str, how int = {
  let open, gate = channel int
  let done, result = channel int
  let handed, ends = channel rchan int
  let _ = try spawn cell apart gate done ends how
  var tasks = buffer task int
  for i in 0..SENDERS {
    let tx, rx = channel int
    try send handed rx
    push tasks (spawn coro one tx i)
  }
  drop handed
  yield ()
  try send open 1
  let sum = try recv result
  var sent = 0
  for i in 0..SENDERS { sent = sent + try await tasks[i] }
  report what sent sum
}

fn main = {
  together ()
  each "a Channel each" FORWARD
  each "the last one first" REVERSE
  each "a reader that only polls" POLL
  exit 0
}
