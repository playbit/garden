-- Only this miniature uses the placement convention in fixed.py.
-- The Boot queue, its replies and a loan queue are transferable.
-- Other constructors stay local.
type Boot = rec order int, reply wchan int

fn accept input rchan Boot = {
  for i in 1..3 {
    let b = try recv input
    assert b.order == i
    try send b.reply i
  }
}

fn one -> int = 1

fn parked out wchan int = { let _ = send out 99 }

fn main = {
  let q, input = channel Boot 2
  let out, answer = channel int 2
  let private, kept = channel int 1
  assert !send q Boot { 0, clone private }
  try send private 73
  assert try recv kept == 73
  try send q Boot { 1, clone out }
  try send q Boot { 2, out }
  let _ = try spawn cell accept input
  assert try recv answer == 1
  assert try recv answer == 2
  for _ in answer { panic "extra answer" }

  let start, jobs = channel cap Memory 2
  let m = try memcreate 4096
  try send start (lend m)
  let local, grants = channel cap Memory 1
  try send local (try recv jobs)
  {
    let g = try recv grants
    assert memsize g == 4096
  }
  await m
  assert memsize m == 4096

  let put, take = channel task int 1
  try send put (spawn coro one ())
  let job = try recv take
  assert try await job == 1

  let wire, pending = channel int
  let t = spawn coro parked wire
  yield ()
  drop t
  yield ()
  for _ in pending { panic "canceled local send was delivered" }
  print "fixed ok\n"
}
