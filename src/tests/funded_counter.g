-- The same counter runs both as a named child and as an independent root.
persist visits int

fn main startup funded.Input = {
  var supplied = startup
  assert supplied.code == 17
  let requests = clone supplied.requests
  drop supplied
  visits = visits + 1
  commit visits
  loop {
    let reply = try recv requests
    try send reply visits
  }
}
