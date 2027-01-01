-- expect: ok
-- run: field 21 3, none 4, bare 5, option 6 none
-- run: loop 1 2 3, chosen 7 8, nested 9 10
-- run: dropped ended, closed false ended, received ended, replaced ended 13
-- run: kept 14 true true, asked 15 16, unread ended
-- A message on a local channel can hold a task, bare, in an option or in a
-- record. Whoever receives it awaits the task or drops it. A message that is
-- never taken drops its task, which cancels it (docs/lang.md 4, "Coroutines").
-- An end of such a channel can go over another local channel.
type Job = rec n int, t opt task int
type Work = rec t task int, n int
type Deep = rec name int, job Job
type Ask = rec n int, reply wchan Work
type Kind = enum#byte Low#0 | High#1
type Note = rec t task int, ok bool, kind Kind

fn give x int -> int = x

-- Waits until its channel closes or it is canceled, then says so.
fn linger rx rchan int -> int = {
  let _ = recv rx
  print " ended"
  0
}
fn field = {
  let w, r = channel Job 2
  let _ = send w (Job { 3, Some (spawn coro give 21) })
  let _ = send w (Job { 4, None })
  var a = try recv r
  if let t = a.t then print " " (try await t) " " a.n
  var b = try recv r
  if let t = b.t then print "?" (try await t) else print ", none " b.n
}
fn bare = {
  let w, r = channel task int 1
  let _ = send w (spawn coro give 5)
  let t = try recv r
  print (try await t)
}
fn option = {
  let w, r = channel opt task int 2
  let _ = send w (Some (spawn coro give 6))
  let _ = send w None
  for _ in 0..2 {
    let got = try recv r
    if let t = got then print " " (try await t) else print " none"
  }
}
fn feed w wchan Work = {
  for i in 1..4 { let _ = send w (Work { spawn coro give i, i }) }
}
fn loops = {
  let w, r = channel Work 1
  let f = spawn coro feed w
  for x in r { print " " (try await x.t) }
  let _ = await f
}
fn choose = {
  let w, r = channel Work 1
  let v, s = channel task int 1
  let _ = send w (Work { spawn coro give 7, 0 })
  select {
    recv r x => if let j = x then print " " (try await j.t)
    recv s x => if let t = x then print "?" (try await t)
  }
  let t = spawn coro give 8
  select { send v t ok => if !ok then print " lost" }
  let u = try recv s
  print " " (try await u)
}
fn nested = {
  let w, r = channel Deep 1
  let _ = send w (Deep { 9, Job { 0, Some (spawn coro give 10) } })
  var got = try recv r
  print " " got.name
  if let t = got.job.t then print " " (try await t)
}
-- Lets the other coroutines run until each of them waits.
fn turn = {
  let t = spawn coro give 0
  let _ = await t
}
fn dropped = {
  let open, hup = channel int 1
  let w, r = channel Job 1
  let _ = send w (Job { 0, Some (spawn coro linger hup) })
  turn ()
  drop r
  turn ()
  drop open
}
fn closed = {
  let open, hup = channel int 1
  let w, r = channel task int 1
  let t = spawn coro linger hup
  turn ()
  drop r
  print " " (send w t)
  turn ()
  drop open
}
fn received = {
  let open, hup = channel int 1
  let w, r = channel Work 1
  let _ = send w (Work { spawn coro linger hup, 1 })
  turn ()
  { let _ = recv r }
  turn ()
  drop open
}
fn replaced = {
  let open, hup = channel int 1
  let w, r = channel Job 1
  let _ = send w (Job { 0, Some (spawn coro linger hup) })
  turn ()
  var got = try recv r
  got.t = Some (spawn coro give 13)
  turn ()
  if let t = got.t then print " " (try await t)
  drop open
}
fn serve r rchan Ask = {
  for ask in r { let _ = send ask.reply (Work { spawn coro give ask.n, 0 }) }
}
fn asked = {
  let asks, r = channel Ask
  let server = spawn coro serve r
  for i in 15..17 {
    let reply, answer = channel Work 1
    let _ = send asks (Ask { i, reply })
    let work = try recv answer
    print " " (try await work.t)
  }
  drop asks
  let _ = await server
}
-- An arm that names nothing drops the task that it receives.
fn unread = {
  let open, hup = channel int 1
  let w, r = channel opt task int 1
  let _ = send w (Some (spawn coro linger hup))
  let other, s = channel int
  turn ()
  select {
    recv r _ => { }
    recv s _ => print "?"
  }
  drop other
  turn ()
  drop open
}
fn main = {
  print "field"
  field ()
  print ", bare "
  bare ()
  print ", option"
  option ()
  print "\nloop"
  loops ()
  print ", chosen"
  choose ()
  print ", nested"
  nested ()
  print "\ndropped"
  dropped ()
  print ", closed"
  closed ()
  print ", received"
  received ()
  print ", replaced"
  replaced ()
  let w, r = channel Note 1
  let _ = send w (Note { spawn coro give 14, true, High })
  let note = try recv r
  print "\nkept " (try await note.t) " " note.ok " " (note.kind == High)
  print ", asked"
  asked ()
  print ", unread"
  unread ()
  print "\n"
}
