fn probe done wchan bool -> int = {
  std.start.read ()
  try send done true
  0
}

fn main = {
  let done, wait = channel bool 1
  let probe = go probe done
  drop probe
  let _ = try recv wait
  exercise 1
}
