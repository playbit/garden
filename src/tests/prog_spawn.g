persist count int

fn launch target prog int, out wchan int -> opt cell = spawn prog target "reader" out in shared

fn main = {
  count = 41
  commit count
  count = 99
  let target = prog prog_reader.main
  let data = encode target
  let frombytes = try decode prog int data
  let out, inbox = channel int
  let reader = try launch frombytes out
  let value = try recv inbox
  assert value == 41
  assert try await reader == 0
  print "prog_spawn: committed " value "\n"
  let tx, rx = channel int
  let _ = try spawn prog prog_reader.main "receiver" rx in shared
  try send tx 41
  if send tx 0 then panic "reader still open"
  let a, b = channel int
  if let _ = spawn prog frombytes "missing" a then panic "missing binding accepted"
  if let _ = recv b then panic "refused writer still open"
  print "prog_spawn: missing binding refused\n"
  let zero = arr 32 byte
  let missing = try decode prog int (encode zero)
  let w, _ = channel int
  if let _ = spawn prog missing w in shared then panic "unknown hash accepted"
  print "prog_spawn: unknown hash refused\n"
  let wrong = try decode prog u64 data
  let u, _ = channel u64
  if let _ = spawn prog wrong u in shared then panic "wrong boot type accepted"
  print "prog_spawn: boot type mismatch refused\n"
}
