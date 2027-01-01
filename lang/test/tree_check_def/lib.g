persist mine int

global other int

persist spare buffer int
persist kept buffer int

fn forget = trim kept

-- The message has the function's own name, without its namespace.
fn holds = {
  let v = kept[0..1]
  forget ()
  assert v.len == 1
}

fn once n int, f (fn int) = f n

fn worker = {
  other = 1
  mine = 2
}

-- A root that only another program uses is not the one to name.
fn starts = {
  push spare 1
  once 1 { _ => forget () }
  let _ = spawn prog worker "w"
}

fn step = { }

fn stepper = {
  let t = spawn coro step ()
  let _ = await t
}

-- The coroutines of a program it starts run in a cell of their own, so
-- they do not end a reference held here.
fn apart = {
  let v = kept[0..1]
  let _ = try spawn prog stepper ()
  assert v.len == 1
}

type Doc = rec n int, items buffer int

persist doc Doc

fn fresh -> buffer int = {
  yield ()
  buffer int
}

-- The value of an assignment is made before its place is found, so it may
-- suspend. A place under an index is found first.
fn refill = {
  stepper ()
  doc.items = fresh ()
}

type Span = rec v view int

fn span v view int -> Span = Span { v }

-- A message names a global without its namespace.
fn stowed = {
  let s = span kept[0..1]
  assert s.v.len == 1
}

fn lends -> view int = kept[0..1]

fn handed = {
  let t = spawn coro lends ()
  let _ = await t
}
