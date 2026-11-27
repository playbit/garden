persist count int

fn launch target prog int, out wchan int -> opt cell = spawn target "reader" out in shared

fn main = {
  count = 41
  commit count
  count = 99
  let target = prog progreader.main
  let data = encode target
  let frombytes = try decode prog int data
  let out, inbox = channel int
  let child = try launch frombytes out
  let value = try recv inbox
  assert value == 41
  print "progspawn: committed " value "\n"
  let tx, rx = channel int
  let receiver = try spawn (prog progreader.main) "receiver" rx in shared
  try send tx 41
  if send tx 0 then panic "reader still open"
  let a, b = channel int
  if let bad = spawn frombytes "missing" a then panic "missing binding accepted"
  if let extra = recv b then panic "refused writer still open"
  print "progspawn: missing binding refused\n"
  let zero = arr 32 byte
  let missing = try decode prog int (encode zero)
  let w, r = channel int
  if let bad = spawn missing w in shared then panic "unknown hash accepted"
  print "progspawn: unknown hash refused\n"
  let wrong = try decode prog u64 data
  let u, v = channel u64
  if let bad = spawn wrong u in shared then panic "wrong boot type accepted"
  print "progspawn: boot type mismatch refused\n"
}
