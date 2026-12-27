-- run: stacks: held
-- Values held while a coroutine waits keep their data stacks. main and two
-- coroutines each hold results of every kind across waits, while others
-- write over all the stacks their own calls take (docs/lang.md 3, "Data
-- stacks"). Before, what a coroutine called could overlap what a function
-- called by main held.

type Named = rec name str, scores slice int, n int

fn fill xs ref buffer int, v int = { for _ in 0..8 { push xs v } }

fn ok xs view int, v int -> bool = {
  if xs.len != 8 then return false
  for x in xs { if x != v then return false }
  true
}

fn same xs slice int, v int -> bool = {
  if xs.len != 8 then return false
  for x in xs { if x != v then return false }
  true
}

fn make v int -> buffer int = {
  var xs = buffer int
  fill xs v
  xs
}

fn pair v int -> buffer int, buffer int = {
  var xs = buffer int
  var ys = buffer int
  fill xs v
  fill ys (v + 1)
  xs, ys
}

fn named v int -> Named = {
  var xs = arr 8 int
  for i in 0..8 { xs[i] = v }
  Named { "held", xs, v }
}

fn say what str, good bool = if !good then {
  print "stacks: " what " overwritten\n"
  panic "held stacks"
}

-- Overwrite as many stacks as an ordinary call can take.
fn scribble = {
  var a = make 91
  var b = make 92
  let c, d = pair 93
  let e = named 95
  assert ok a 91 && ok b 92 && ok c 93 && ok d 94 && same e.scores 95
}

fn worker = loop {
  scribble ()
  yield ()
}

fn wait = for _ in 0..3 { yield () }

fn tick -> int = {
  yield ()
  1
}

fn one = {
  let xs = make 7
  wait ()
  say "callee" (ok xs 7)
}

fn two = {
  let xs = make 6
  let ys = make 5
  one ()
  wait ()
  say "nested" (ok xs 6 && ok ys 5)
}

fn shared v int -> bool = {
  let xs = make v
  wait ()
  scribble ()
  wait ()
  ok xs v
}

fn deep = {
  let a = make 1
  let b = make 2
  let c = make 3
  let d = make 4
  wait ()
  say "while a coroutine runs a shared function" (ok a 1 && ok b 2 && ok c 3 && ok d 4)
}

fn sharer out wchan int = {
  let good = shared 21
  assert good
  try send out 1
}

fn with body (fn view int) = {
  let xs = make 8
  body xs[0..xs.len]
  say "around a block" (ok xs 8)
}

fn loops = {
  var good = true
  var n = 0
  for x in make 9 {
    good = good && x == 9
    yield ()
    n = n + 1
  }
  say "loop over a result" (good && n == 8)
  let xs, ys = pair 10
  let e = named 12
  wait ()
  say "tuple and record" (ok xs 10 && ok ys 11 && same e.scores 12 && e.name[0] == 104)
}

fn check xs view int, v int, n int -> bool = ok xs v && n == 1

fn args = {
  say "argument" (check (make 13) 13 (tick ()))
  let e = Named { (named 14).name, (named 15).scores, tick () }
  say "fields" (same e.scores 15 && e.name[3] == 100)
}

fn produce v int -> arr 8 int = {
  let ys = make v
  var xs = arr 8 int
  wait ()
  for i in 0..8 { xs[i] = ys[i] }
  xs
}

fn tasks = {
  let xs = make 16
  let t = spawn coro produce 17
  let ys = try await t
  let zs = produce 18
  wait ()
  say "task and callee results" (ok xs 16 && same ys[0..8] 17 && same zs[0..8] 18)
}

fn spawner = { let _ = spawn coro worker }
fn ticker tx wchan int = try send tx (tick ())

fn choose = {
  let xs = make 19
  let tx, rx = channel int
  let _ = spawn coro ticker tx
  select { recv rx v => assert try v == 1 }
  wait ()
  say "select" (ok xs 19)
}

fn all = {
  one ()
  two ()
  with { xs =>
    wait ()
    say "inside a block" (ok xs 8)
  }
  loops ()
  args ()
  tasks ()
  choose ()
  say "shared" (shared 20)
  deep ()
}

fn main = {
  let _ = spawn coro spawner
  let a = spawn coro all
  let b = spawn coro all
  all ()
  try await a
  try await b
  print "stacks: held\n"
}
