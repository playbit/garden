-- expect: ok
-- build: E025 ?:0 Schema a capability in Kind has no fixed offset
-- build: E024 ?:0 NotFlat arr 2 str holds str
-- build: E024 ?:0 NotFlat Reply holds view byte
-- What a channel inside a message moves is a message too: as the program's
-- argument, a sent value and a spawned function's argument.
type Reply = rec n int, body view byte
type Ask = rec n int, out arr 2 opt wchan Reply
type Kind = enum Held m cap Memory | Free
type Job = rec n int, out opt wchan arr 2 str
fn worker j Job = print j.n "\n"
fn main a Ask = {
  let w, r = channel rchan Kind 1
  drop w
  drop r
  let c = try spawn cell worker (Job { 1, None })
  drop c
  print a.n "\n"
}
