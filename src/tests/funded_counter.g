-- The same counter runs both as a named child and as an independent root.
persist visits int

fn main = {
  let _, requests = endpoint wchan int
  visits = visits + 1
  commit visits
  loop {
    let reply = try recv requests
    try send reply visits
  }
}
