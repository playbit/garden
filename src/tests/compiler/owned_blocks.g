-- run: owned callbacks: 42
-- A leaked writer leaves the last receive waiting. Early returns
-- unwind the callback and its inlined caller, never captured slots.
type Pair = rec writer wchan int, other wchan int

fn relay pair Pair, skip bool, body (fn wchan int) = {
  if skip then return
  let writer = clone pair.writer
  body writer
}

fn nested pair Pair, body (fn wchan int) = relay pair false { out => body out }

fn forward pair Pair = {
  nested pair { out =>
    try send out 42
    return from forward
  }
  panic "callback should leave forward"
}

fn main = {
  let output, inbox = channel int 1
  relay Pair { clone output, clone output } true { _ => panic "skipped callback" }
  nested Pair { clone output, clone output } { _ => return }
  forward Pair { clone output, clone output }
  drop output
  let answer = try recv inbox
  if let _ = recv inbox then panic "extra"
  print "owned callbacks: " answer "\n"
}
