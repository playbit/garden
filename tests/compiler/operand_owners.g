-- run: built with the old one closed, from a function closed, in a block closed, kept 3
-- run: left a construction closed, a spawn closed, a turn closed, a try closed
-- run: replaced with the old one closed, in a loop closed closed, kept 3 open
-- run: left the header of a loop closed, of one over a call closed, in a spawn closed, by a select closed used
-- run: given a new owner closed closed, by address closed closed, in a loop closed closed, kept used closed
-- run: assigned after a drop used closed, after a move used closed, in a loop closed closed
-- run: records assigned in a loop closed
-- run: mapped by a later operand 1 4103, received into a field 8192
-- run: options through a choice and back 1 closed, by a select 1 closed, kept from its name 1 3 closed
-- run: a view that goes in one branch 4097 8192
-- run: awaited in a local 5 again 0 kept 1, a field 6 again 0 kept 1, through a ref 7 again 0 kept 1
-- run: awaited in an element 8 kept 1, an immutable record 9 again 0, a global 10 kept 1, replaced meanwhile 0 then 12
type Own = rec n int, name str, tx wchan int
type Tap = rec n int, tx wchan int
type Pair = rec tap Tap, n int
type Loose = rec tx wchan int, n int
type Region = rec memory cap Memory, data view byte in memory
type Slot = rec mem opt cap Memory, n int
type Name = rec text str, n int
type Held = rec tx wchan int, name Name, n int

-- An owner's channel closes with it. A clone of the reader sees that.
fn state rx rchan int -> str = select {
  recv rx m => if let _ = m then "used" else "closed"
  default => "open"
}
fn own tx wchan int, n int -> opt Own = Some Own { n, "a text past fifteen bytes", tx }
fn next old rchan int, tx wchan int, n int -> opt Own = {
  print (state old)
  own tx n
}
fn set r ref opt Own, old rchan int, tx wchan int = { r = next old tx 2 }

-- An option that is built in its place drops its old owner first, as a
-- record on a data stack does (docs/lang.md 2, "The order of evaluation").
fn replace = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, _ = channel int 1
  var x = own a 0
  print "built with the old one "
  x = next was_a b 1
  print ", from a function "
  set (ref x) was_b c
  print ", in a block "
  let n = {
    x = next was_c d 3
    1
  }
  print ", kept " (if let v = x then v.n + n - 1 else 0) "\n"
}

-- An owner given by name stays with its binding until the form that takes
-- it is complete, so a later operand that leaves closes it.
fn build tx wchan int, leave bool -> int = {
  let tap = Tap { 1, tx }
  let pair = Pair { tap, (if leave then return 0 else 2) }
  pair.n
}
fn hold tap Tap, n int = {
  yield ()
  print tap.n n
}
fn start tx wchan int, leave bool -> int = {
  let tap = Tap { 1, tx }
  let task = spawn coro hold tap (if leave then return 0 else 2)
  let _ = await task
  1
}
fn turn txs rchan wchan int, leave bool = {
  for tx in txs {
    let tap = Tap { 1, tx }
    let pair = Pair { tap, (if leave then continue else 2) }
    assert pair.n == 2
  }
}
fn unwrap tx wchan int, leave bool -> int = {
  let tap = Some (Tap { 1, tx })
  let pair = Pair { try tap, (if leave then return 0 else 2) }
  pair.n
}
fn leave = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  assert build a true == 0
  print "left a construction " (state was_a)
  assert start b true == 0
  print ", a spawn " (state was_b)
  let txs, given = channel wchan int 1
  try send txs c
  drop txs
  turn given true
  print ", a turn " (state was_c)
  assert unwrap d true == 0
  print ", a try " (state was_d) "\n"
}

-- A record with a field on the data stack closes the owner of the record
-- that it replaces before that field is built. The new owner stays.
fn name n int -> Name = Name { (if n == 0 then "none" else "a text past fifteen bytes"), n }
fn named old rchan int, n int -> Name = {
  print (state old)
  name n
}
fn swap = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  var held = Held { a, (name 0), 0 }
  print "replaced with the old one "
  held = Held { b, (named was_a 1), held.n + 1 }
  let txs, given = channel wchan int 2
  try send txs c
  try send txs d
  drop txs
  for tx in given { held = Held { tx, (name 2), held.n + 1 } }
  print ", in a loop " (state was_b) " " (state was_c) ", kept " held.n " " (state was_d) "\n"
}

-- The header of a loop runs before the loop does, so a break or continue
-- there leaves the loop around it, and the operand that the header is in.
fn some n int -> arr int = {
  var out = buffer 4 int
  for i in 0..n { push out i }
  copy out[0..n]
}
fn header txs rchan wchan int, how int = {
  for tx in txs {
    let tap = Tap { 1, tx }
    let pair = Pair { tap, { for _ in 0..(if how == 0 then break else if how == 1 then continue else 1) { yield () }; 2 } }
    assert pair.n == 2
  }
}
fn called txs rchan wchan int, stay bool = {
  for tx in txs {
    let tap = Tap { 1, tx }
    let pair = Pair { tap, { for i in some (if stay then 2 else break) { assert i < 2 }; 2 } }
    assert pair.n == 2
  }
}
fn started txs rchan wchan int, stay bool = {
  for tx in txs {
    let tap = Tap { 1, tx }
    let task = spawn coro hold tap (if true then { for _ in 0..(if stay then 1 else break) { yield () }; 2 } else 0)
    let _ = await task
  }
}
fn offered txs rchan wchan int, out wchan wchan int, stay bool = {
  for tx in txs {
    select {
      send out tx _ => print "sent"
      send out { for _ in 0..(if stay then 1 else break) { yield () }; let a, _ = channel int; a } _ => print "sent"
    }
  }
}
fn one tx wchan int -> rchan wchan int = {
  let txs, given = channel wchan int 1
  try send txs tx
  given
}
fn headers = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  let e, was_e = channel int 1
  header (one a) 0
  print "left the header of a loop " (state was_a)
  called (one b) false
  print ", of one over a call " (state was_b)
  started (one c) false
  print ", in a spawn " (state was_c)
  let out, _ = channel wchan int 1
  offered (one d) out false
  print ", by a select " (state was_d)
  try send e 1
  header (one e) 1
  print " " (state was_e) "\n"
}

-- A field on the data stack is built after its record has taken the other
-- operands, so it can give their names new owners. Both close if it leaves.
fn see tx ref wchan int = {
  print ""
}
fn renew a wchan int, b wchan int, leave bool -> int = {
  var tx = a
  let held = Held { tx, (if true then { tx = b; if leave then return 0; name 2 } else name 1), 5 }
  held.name.n
}
fn lent a wchan int, b wchan int, leave bool -> int = {
  var tx = a
  see (ref tx)
  let held = Held { tx, (if true then { tx = b; if leave then return 0; name 2 } else name 1), 5 }
  held.name.n
}
fn turns a wchan int, bs rchan wchan int, leave bool -> int = {
  var tx = a
  let held = Held { tx, (if true then { for b in bs { if leave then return 0; tx = b }; name 2 } else name 1), 5 }
  held.name.n
}
fn renewed = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  let e, was_e = channel int 1
  let g, was_g = channel int 1
  assert renew a b true == 0
  print "given a new owner " (state was_a) " " (state was_b)
  assert lent c d true == 0
  print ", by address " (state was_c) " " (state was_d)
  assert turns e (one g) true == 0
  print ", in a loop " (state was_e) " " (state was_g)
  let h, was_h = channel int 1
  let i, was_i = channel int 1
  try send h 1
  assert lent h i false == 2
  print ", kept " (state was_h) " " (state was_i) "\n"
}

-- A handle whose address was taken lives in memory. One that was dropped
-- or moved is still there when its binding gets a new one.
fn after_drop a wchan int, b wchan int = {
  var tx = a
  see (ref tx)
  drop tx
  tx = b
  see (ref tx)
}
fn after_move a wchan int, b wchan int = {
  var tx = a
  see (ref tx)
  let pair = Loose { tx, 1 }
  tx = b
  see (ref tx)
  assert pair.n == 1
}
fn each_turn a wchan int, bs rchan wchan int = {
  var tx = a
  see (ref tx)
  drop tx
  for b in bs { tx = b }
  see (ref tx)
}
type Named = rec text str, tx wchan int
fn records tx wchan int, how int = {
  var tap = Tap { 9, clone tx }
  var may = Some (clone tx)
  var named = Named { "a text past fifteen bytes", clone tx }
  drop tap
  drop may
  drop named
  for i in 0..3 {
    tap = Tap { i, clone tx }
    may = Some (clone tx)
    for _ in 0..2 { named = Named { "b", clone tx } }
    if i == how then return
  }
  assert tap.n == 2 && named.text.len == 1
}
fn assigned = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, was_c = channel int 1
  let d, was_d = channel int 1
  let e, was_e = channel int 1
  let g, was_g = channel int 1
  try send a 1
  after_drop a b
  print "assigned after a drop " (state was_a) " " (state was_b)
  try send c 1
  after_move c d
  print ", after a move " (state was_c) " " (state was_d)
  each_turn e (one g)
  print ", in a loop " (state was_e) " " (state was_g) "\n"
  let h, was_h = channel int
  for how in 0..4 { records (clone h) how }
  drop h
  print "records assigned in a loop " (state was_h) "\n"
}

-- A construction can map a Memory that it has taken by name.
fn region n int -> int = {
  let m = try memcreate 4096
  let r = Region { m, (if n == 0 then return 1 else try map m) }
  r.data[0] = 7
  r.data.len + int r.data[0]
}
fn received -> int = {
  let tx, rx = channel cap Memory 1
  var slot = Slot { n = 1 }
  try send tx (try memcreate 8192)
  slot.mem = recv rx
  if let m = slot.mem then memsize m else slot.n
}

-- An option that a choice gives by name moves to its new binding, so
-- the old name can have a new owner, which can be the same option.
fn made t ref Tap, n int -> opt Held = Some Held { clone t.tx, (name n), n }
fn shown v opt Held, n int = {
  if let h = v then { assert h.name.text.len == 25 && h.name.n == h.n; print " " (h.n + n) } else print " none"
}
fn returned t ref Tap, n int = {
  var c = made t 1
  var e = if n > 4 then made t 2 else c
  c = if n > 8 then made t 4 else e
  shown c 0
}
fn polled t ref Tap, n int = {
  let _, idle = channel int
  var c = made t 1
  var e = if n > 4 then made t 2 else c
  c = select { recv idle _ => made t 4; default => e }
  shown c 0
}
fn renamed t ref Tap, n int = {
  var c = made t 1
  let e = if n > 4 then made t 2 else c
  c = made t 3
  if let h = e then { assert h.name.text.len == 25; print " " h.n }
  shown c 0
}
fn choices = {
  print "options through a choice and back"
  for how in 0..3 {
    let tx, rx = channel int
    var t = Tap { 1, tx }
    if how == 0 then returned (ref t) 1
    else if how == 1 then { print ", by a select"; polled (ref t) 1 }
    else { print ", kept from its name"; renamed (ref t) 1 }
    drop t
    print " " (state rx)
  }
  print "\n"
}

-- A view goes with its owner in one branch and stays in the other.
type Bytes = rec mem cap Memory, bytes view byte in mem
fn whole b Bytes -> int = b.bytes.len
fn branches n int -> int = {
  let mem = try memcreate (4096 * n)
  let v = try map mem
  if n > 1 then whole (Bytes { mem, v }) else v.len + 1
}

-- Await uses an option's task where it is, also under try: the option keeps
-- it. A second await finds it done, and one whose task is replaced while it
-- waits gives nothing.
type Job = rec n int, task opt task int
type Crew = rec lead Job, rest arr 2 opt task int
global shared Job
fn later n int -> int = {
  yield ()
  n
}
fn again j ref Job = {
  print (try await (try j.task))
  print " again " (if let n = await (try j.task) then n else 0) " kept " (if j.task then 1 else 0)
}
fn another = {
  yield ()
  shared.task = Some (spawn coro later 12)
}
fn awaits = {
  var t = Some (spawn coro later 5)
  print "awaited in a local " (try await (try t))
  print " again " (if let n = await (try t) then n else 0) " kept " (if t then 1 else 0)
  var crew = Crew { Job { 1, Some (spawn coro later 6) }, arr 2 opt task int }
  print ", a field " (try await (try crew.lead.task))
  print " again " (if let n = await (try crew.lead.task) then n else 0) " kept " (if crew.lead.task then 1 else 0)
  crew.lead.task = Some (spawn coro later 7)
  print ", through a ref "
  again (ref crew.lead)
  crew.rest[1] = Some (spawn coro later 8)
  print "\nawaited in an element " (try await (try crew.rest[1])) " kept " (if crew.rest[1] then 1 else 0)
  let fixed = Job { 2, Some (spawn coro later 9) }
  print ", an immutable record " (try await (try fixed.task))
  print " again " (if let n = await (try fixed.task) then n else 0)
  shared.task = Some (spawn coro later 10)
  print ", a global " (try await (try shared.task)) " kept " (if shared.task then 1 else 0)
  shared.task = Some (spawn coro later 11)
  let other = spawn coro another
  print ", replaced meanwhile " (if let n = await (try shared.task) then n else 0)
  let _ = await other
  print " then " (try await (try shared.task)) "\n"
}

fn main = {
  replace ()
  leave ()
  swap ()
  headers ()
  renewed ()
  assigned ()
  print "mapped by a later operand " (region 0) " " (region 1) ", received into a field " (received ()) "\n"
  choices ()
  print "a view that goes in one branch " (branches 1) " " (branches 2) "\n"
  awaits ()
}
