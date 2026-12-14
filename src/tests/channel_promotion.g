-- run: channel promotion: accepted writer kept before parked offer
type Grant = rec writer opt wchan int

type Offer = rec nested opt wchan opt wchan int, writer opt wchan int

fn park tx wchan opt wchan int, writer wchan int = { assert !send tx (Some writer) }
fn release tx wchan Offer = { drop tx }

-- The imported writer can move whole only once. The parked send must
-- wait until the later, already accepted outer message moves it.
fn main = {
  let _, inbox = endpoint Grant
  var grant = try recv inbox
  let writer = if let w = grant.writer then w else panic "missing writer"
  let inner, buffered = channel opt wchan int 1
  try send inner None
  let outer, accepted = channel Offer 2
  try send outer Offer { clone inner, None }
  try send outer Offer { None, clone writer }
  let parked = spawn coro park inner writer
  yield ()
  let _ = try spawn cell release outer
  var first = try recv accepted
  var last = try recv accepted
  try await parked
  let tx = if let w = first.nested then w else panic "missing nested writer"
  drop tx
  let first_value = try recv buffered
  if let _ = first_value then panic "buffered None lost"
  if let _ = recv buffered then panic "parked value crossed"
  if let w = last.writer then try send w 42 else panic "accepted writer lost"
  print "channel promotion: accepted writer kept before parked offer\n"
}
