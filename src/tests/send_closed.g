-- run: send_closed: refused, its reader went, the other message kept its own
-- A task waits to send a record with a handle when another task closes the
-- Channel and opens a new one, which takes the same place in the runtime. The
-- message that was refused must still give up its own handle and no other.

type Link = rec n int, next rchan int
type Ends = rec tx wchan Link, rx rchan Link

fn make -> Ends = {
  let tx, rx = channel Link
  Ends { tx, rx }
}

global ends Ends = make ()

fn sender r rchan int -> bool = send ends.tx Link { n = 12345, next = r }

fn main = {
  let tx, rx = channel int 1
  let sent = spawn coro sender rx
  yield ()
  ends = make ()
  let other, kept = channel int 1
  assert !try await sent
  assert !send tx 1
  try send other 2
  assert try recv kept == 2
  print "send_closed: refused, its reader went, the other message kept its own\n"
  exit 0
}
