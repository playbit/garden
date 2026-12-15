-- Run two copies on the opposite ends of one duplex boot Channel.
fn take -> wchan int, rchan int = endpoint int
fn deliver out wchan int = try send out 42

fn main = {
  let out, inbox = take ()
  let reader = clone inbox
  drop inbox
  -- Moving the only writer must leave the reader here.
  let sender = try spawn cell deliver out
  assert try recv reader == 42
  assert try await sender == 0
  drop reader
  print "boot pair received 42 and collected sender\n"
  -- A later Channel may already occupy the old record.
  let _, _ = channel int
  let _, _ = take ()
  panic "reacquired boot endpoint"
}
