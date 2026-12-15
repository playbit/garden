-- expect: ok
-- lang/test.sh checks the emitted placements. A shared helper can export
-- either argument. Only the second call takes that branch.
type Pair = rec private wchan int, shared wchan int
type Envelope = rec inside opt wchan int
global saved opt wchan int

fn other rx rchan Envelope = { drop rx }
fn release tx wchan int = { drop tx }
fn relay tx wchan int -> wchan int = clone tx
fn publish tx wchan int, remote bool = {
  if remote then { let _ = try spawn cell release tx }
}
fn pass arg T, usearg (fn T) = usearg arg
fn worker tx wchan int = try send tx 42

fn main = {
  let a, b = channel int 1
  let c, _ = channel int 2
  var ends = Pair { a, c }
  let task = spawn coro worker (clone ends.private)
  assert try recv b == 42
  try await task
  saved = Some (relay (clone ends.shared))
  let out, inbox = channel Envelope
  let _ = try spawn cell other inbox
  select {
    send out Envelope { clone (try saved) } _ => { }
    default => { }
  }
  let e, _ = channel int 3
  let g, _ = channel int 4
  publish e false
  publish g true
  -- A generic block's declaration still names T when these uses export it.
  let i, _ = channel int 5
  pass i { x => let _ = try spawn cell release x }
  let j, _ = channel int 6
  pass j { let _ = try spawn cell release it }
}
