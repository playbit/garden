persist visits int

fn quiet = { }

-- The grandchild owns itself. Its parent has gone away by the time
-- the root sleeps. A stop can race any one of these admissions.
fn race inbox rchan cell = {
  let me = try recv inbox
  loop {
    if let h = spawn cell quiet () then { let _ = await h }
  }
  drop me
}

fn parent = {
  let out, inbox = channel cell 1
  let child = try spawn cell race inbox
  try send out child
}

fn main = {
  visits = visits + 1
  commit visits
  let h = try spawn cell parent ()
  assert try await h == 0
  std.time.sleep 30sec
}
