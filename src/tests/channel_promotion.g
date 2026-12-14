-- run: channel promotion: accepted writer kept before parked offer
type Grant = rec writer opt wchan int

type Offer = rec nested opt wchan opt wchan int, writer opt wchan int

fn park tx wchan opt wchan int, writer wchan int, finished wchan bool = {
  try send finished (send tx (Some writer))
}

fn release tx wchan Offer = { drop tx }

-- The imported writer can move whole only once. The parked send must
-- wait until the later, already accepted outer message moves it.
-- Fill every Bedrock slot so the first offer waits for room without
-- transferring the writer. The outer send can still move it whole.
fn main = {
  let _, inbox = endpoint Grant
  var grant = try recv inbox
  let writer = if let w = grant.writer then w else panic "missing writer"
  let inner, buffered = channel opt wchan int 16
  for _ in 0..16 { try send inner None }
  let outer, accepted = channel Offer 2
  try send outer Offer { clone inner, None }
  let finished, result = channel bool 1
  let parked = spawn coro park inner (clone writer) finished
  yield ()
  select {
    recv result _ => panic "first offer did not wait"
    default => { }
  }
  try send outer Offer { None, writer }
  let _ = try spawn cell release outer
  var first = try recv accepted
  var last = try recv accepted
  let tx = if let w = first.nested then w else panic "missing nested writer"
  drop tx
  for _ in 0..16 {
    let prior = try recv buffered
    if let _ = prior then panic "buffered None lost"
  }
  assert !try recv result
  try await parked
  if let _ = recv buffered then panic "parked value crossed"
  if let w = last.writer then try send w 42 else panic "accepted writer lost"
  print "channel promotion: accepted writer kept before parked offer\n"
}
