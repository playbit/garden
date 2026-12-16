fn main startup funded.Input = {
  var supplied = startup
  assert supplied.code == 17
  let requests = clone supplied.requests
  drop supplied
  let out, input = channel wchan int
  let probe, _ = channel int
  var next = funded.prepare input probe
  next.extra = None
  let _ = try spawn prog funded_counter.main "home" next
  loop { try send out (try recv requests) }
}
