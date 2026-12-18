persist count int

fn launch target prog wchan int, out wchan int -> opt cell = spawn prog target "writer" out in shared

fn main = {
  count = 41
  commit count
  count = 99
  let target = prog prog_writer.main
  let data = encode target
  let frombytes = try decode prog wchan int data
  let out, inbox = channel int
  let writer = try launch frombytes out
  let value = try recv inbox
  assert value == 41
  assert try await writer == 0
  print "prog_spawn: committed " value "\n"
  let reversed = try decode prog rchan int data
  let refused, end = channel int
  if let _ = spawn prog reversed "wrong" end in shared then panic "wrong direction accepted"
  assert !send refused 0
  print "prog_spawn: direction mismatch refused\n"
  let tx, rx = channel int 1
  try send tx 41
  let receiver = try spawn prog prog_reader.main "receiver" rx in shared
  assert try await receiver == 0
  if send tx 0 then panic "reader still open"
  let a, b = channel int
  if let _ = spawn prog frombytes "missing" a then panic "missing binding accepted"
  if let _ = recv b then panic "refused writer still open"
  print "prog_spawn: missing binding refused\n"
  let zero = arr 32 byte
  let missing = try decode prog wchan int (encode zero)
  let w, closed = channel int
  if let _ = spawn prog missing w in shared then panic "unknown hash accepted"
  if let _ = recv closed then panic "missing program kept its argument"
  print "prog_spawn: unknown hash refused\n"
  let wrong = try decode prog wchan u64 data
  let u, _ = channel u64
  if let _ = spawn prog wrong u in shared then panic "wrong boot type accepted"
  print "prog_spawn: boot type mismatch refused\n"
}
