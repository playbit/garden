-- run: begun
-- run: main true 2
-- run: first 1irst second 6econd 42 37 count 3
-- run: begun
-- run: child 5 4096 7 3
-- run: main 4096 7 3
-- run: record one 3
-- run: closed over 9
-- run: last 299 4096
-- run: waited 202 9
-- run: late 2 true
-- run: late 1 false
-- run: number 60
-- run: late 2 true
-- run: late 1 false
-- run: bytes 8
-- run: late 2 true
-- run: late 1 false
-- run: port 4
-- A global's initializer can start a task. The tasks run before the entry,
-- in every cell of the program, and their handles stay in the globals.
type Big = rec a arr 12 int, n int
type Ends = rec tx opt wchan int, rx opt rchan int
type Work = rec name str, job opt task int

global ready bool
global count int

fn begin -> int = {
  ready = true
  print "begun\n"
  1
}
fn letters text str, n int -> arr byte = {
  count = count + 1
  yield ()
  var out = copy text
  out[0] = byte (48 + n)
  out
}
fn start n int -> task arr byte = spawn coro letters "second" n
fn fill -> Big = {
  var b = Big { n = 5 }
  b.a[11] = 37
  b
}
fn big b Big -> Big = {
  yield ()
  var c = b
  c.n = c.n + c.a[11]
  count = count + 1
  c
}
fn pair -> Ends = {
  let tx, rx = channel int 4
  Ends { Some tx, Some rx }
}
fn pump out wchan int, memory cap Memory -> int = {
  try send out (memsize memory)
  try send out 7
  3
}
fn feed -> task int = {
  let all = ref ends
  let held = all.tx
  spawn coro pump (try held) (try memcreate 4096)
}
fn add a int, b int -> int = {
  yield ()
  a + b
}
fn slow n int -> int = {
  for _ in 0..n { yield () }
  n
}
fn forever -> int = {
  loop { yield () }
}

global service task int = spawn coro begin
global first task arr byte = spawn coro letters "first" 1
global second task arr byte = start 6
global third task Big = spawn coro big (fill ())
global never task int = spawn coro forever
global ends Ends = pair ()
global pumped task int = feed ()
global work Work = Work { "one", Some (spawn coro add 1 2) }
global memory cap Memory = try memcreate 8192
global shared task int = spawn coro slow 0
global next task int = spawn coro slow 0

fn drain who str = {
  let all = ref ends
  let held = all.rx
  let rx = try held
  print who " " (try recv rx) " " (try recv rx) " " (try await pumped) "\n"
}
fn child n int = {
  drain (if n == 5 then "child 5" else "child")
}
fn take_job -> task int = {
  let w = ref work
  let held = w.job
  try held
}
fn wait n int -> int = {
  if let v = await shared then return n * 100 + v
  n
}
fn late n int -> int = {
  if let _ = await shared then print "late " n " true\n" else print "late " n " false\n"
  n
}
-- Give back the waiter that got nothing, with the task's slot free.
fn outrun -> task int = {
  shared = spawn coro slow 2
  let early = spawn coro late 1
  yield ()
  let other = spawn coro late 2
  assert try await other == 2
  early
}
fn cancel waiter task int = {
  for _ in 0..3 { yield () }
  drop waiter
  yield ()
}
fn number n int -> int = {
  yield ()
  n
}
fn bytes n int -> arr byte = {
  yield ()
  encode n
}
fn port tx wchan int -> Ends = {
  yield ()
  Ends { Some tx, None }
}
fn later -> int = try await next
fn main = {
  print "main " ready " " count "\n"
  assert try await service == 1
  let x = try await first
  let y = try await second
  let z = try await third
  print "first " x " second " y " " z.n " " z.a[11] " count " count "\n"
  let cell = try spawn cell child 5
  assert try await cell == 0
  drain "main"
  let job = take_job ()
  let sum = try await job
  print "record " work.name " " sum "\n"
  -- A handle that replaces another one drops it.
  service = spawn coro slow 9
  print "closed over " (try await service) "\n"
  for i in 0..300 {
    service = spawn coro add i 0
    memory = try memcreate 4096
    if i % 16 == 0 then yield ()
  }
  print "last " (try await service) " " (memsize memory) "\n"
  -- The last of two waiters gets the result. The other one, canceled when
  -- the task's slot may have a new owner, leaves that one's waiter alone.
  shared = spawn coro slow 2
  let a = spawn coro wait 1
  let b = spawn coro wait 2
  let shown = try await b
  next = spawn coro slow 9
  let c = spawn coro later
  yield ()
  yield ()
  drop a
  print "waited " shown " " (try await c) "\n"
  -- That slot can also hold a finished task of any type by then.
  {
    let waiter = outrun ()
    let t = spawn coro number 60
    cancel waiter
    print "number " (try await t) "\n"
  }
  {
    let waiter = outrun ()
    let t = spawn coro bytes 60
    cancel waiter
    print "bytes " (try await t).len "\n"
  }
  {
    let waiter = outrun ()
    let tx, rx = channel int 1
    let t = spawn coro port (clone tx)
    cancel waiter
    var made = try await t
    if let own = made.tx then try send own 4
    print "port " (try recv rx) "\n"
  }
}
