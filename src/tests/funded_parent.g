fn main = {
  let _, requests = endpoint wchan int
  let out, input = channel wchan int
  let _ = try spawn prog funded_counter.main "home" input
  loop { try send out (try recv requests) }
}
