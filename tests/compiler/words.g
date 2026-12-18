-- run: words: 42
fn worker a rchan int, b wchan int, v int = {
  try send b ((try recv a) + v)
}
fn main = {
  let tx, rx = channel int
  let out, inbox = channel int 1
  let w = try spawn cell worker rx out 5
  select {
    recv inbox _ => panic "unexpected earlier reply"
    default => { }
  }
  select { send tx 37 ok => assert ok }
  let n = select { recv inbox r => try r }
  assert n == 42
  assert try await w == 0
  assert !(send tx 9)
  if let _ = recv inbox then panic "extra reply"
  print "words: " n "\n"
  exit 0
}
