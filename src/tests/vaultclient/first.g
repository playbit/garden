fn probe done wchan bool -> int = {
  std.start.read ()
  assert std.start.readboot
  try send done true
  0
}

fn main = {
  let done, wait = channel bool 2
  let first = spawn coro probe (clone done)
  let second = spawn coro probe done
  drop first
  drop second
  let _ = try recv wait
  let _ = try recv wait
  exercise 1
}
