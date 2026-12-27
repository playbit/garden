-- tests.ride_share: a send that rides with its recv's WAIT while pending
-- must not keep another receiver on the same channel from asking for its
-- own message (lang/crtbedrock/send.c g_bedrock_ride; docs/lang.md 4, "A
-- send and the receive after it"). main fills w's one-value buffer, then
-- sends 2 on w, pending until peer receives, and receives from r next:
-- the send rides, and main requests the reply when it reaches recv. Meanwhile second, a coroutine parked on q, gets 0 and parks
-- on its clone of r. peer, after a pause that lets main's send ride, sends
-- 0 on q, 10 and 11 on r (one-value buffer: 11 waits for 10's take), and
-- only then receives w's two values. second must ask for 10 itself, or
-- nothing moves: 11 waits for 10's take, and peer for 11's before it
-- receives from w, and main's request for the time its send completes.
-- run: ride_share: ok

fn main = {
  let qtx, qrx = channel int
  let rtx, rrx = channel int 1
  let wtx, wrx = channel int 1
  let stx, srx = channel int
  let _ = try spawn cell peer stx qtx rtx wrx
  assert try recv srx == 7
  let readytx, readyrx = channel int
  let b = spawn coro second readytx qrx (clone rrx)
  assert try recv readyrx == 1
  try send wtx 1
  try send wtx 2
  let y = try recv rrx
  let z = try await b
  assert y + z == 21
  assert try recv srx == 8
  print "ride_share: ok\n"
}

fn second ready wchan int, q rchan int, r rchan int -> int = {
  try send ready 1
  assert try recv q == 0
  try recv r
}

fn peer s wchan int, q wchan int, r wchan int, w rchan int = {
  try send s 7
  let freq = cpuHz ()
  let t0 = cpuTicks ()
  while cpuTicks () - t0 < freq / 50 { }
  try send q 0
  try send r 10
  try send r 11
  assert try recv w == 1
  assert try recv w == 2
  try send s 8
}
