-- run: keep_slices: ok
-- A slice borrowed from a record keeps its elements when the whole record
-- is replaced (docs/lang.md 3, "Slices"). The new elements go behind the
-- old ones on the same data stack, so a loop takes no more stacks.

type Note = rec name str, marks slice int

type Pair = rec
  a slice int,
  b slice int,
  notes arr 2 Note,
  n int

type Own = rec marks slice int, out wchan int

global saved Note

fn note n int -> Note = {
  var xs = arr 8 int
  for i in 0..8 { xs[i] = n + i }
  Note { "a name too long for a slice header", xs }
}

fn holds xs slice int, n int -> bool = {
  if xs.len != 8 then return false
  for i in 0..8 { if xs[i] != n + i then return false }
  true
}

-- Overwrite the stacks that nothing holds.
fn scribble = {
  let a = note 9000
  let b = note 9100
  let c = note 9200
  assert holds a.marks 9000 && holds b.marks 9100 && holds c.marks 9200
}

fn calls = {
  var keep = note 0
  let first = keep.marks
  let name = keep.name
  for i in 1..200 {
    let old = keep.marks
    keep = note i
    scribble ()
    assert holds first 0 && holds old (i - 1) && holds keep.marks i
  }
  assert name.len == 34 && name[0] == 97 && name[33] == 114
}

fn later n int -> Note = {
  yield ()
  note n
}

fn tasks = {
  var keep = note 0
  let first = keep.marks
  for i in 1..100 {
    let old = keep.marks
    let t = spawn coro later i
    keep = try await t
    scribble ()
    assert holds first 0 && holds old (i - 1) && holds keep.marks i
  }
}

fn pair n int -> Pair = {
  let a = note n
  let b = note (n + 100)
  Pair { a = a.marks, b = b.marks, n = n }
}

-- A construction reads the value it replaces.
fn constructed = {
  var keep = note 1
  let old = keep.marks
  let fresh = note 2
  keep = Note { "another name too long for a header", fresh.marks }
  assert holds old 1 && holds keep.marks 2
  var both = pair 10
  let a = both.a
  for i in 0..9 {
    both = Pair { a = both.b, b = both.a, n = both.n + 1 }
    assert holds both.a (if i % 2 == 0 then 110 else 10)
    assert holds both.b (if i % 2 == 0 then 10 else 110)
  }
  assert holds a 10 && both.n == 19
  let marks = keep.marks
  keep = Note { name = "a longer name in front of the elements that it keeps", marks = keep.marks }
  assert keep.name.len == 52 && keep.name[51] == 115 && holds marks 2 && holds keep.marks 2
}

fn change x Note, n int -> Note = Note { x.name, (note (x.marks[0] + n)).marks }

fn forms n int = {
  var keep = note n
  let old = keep.marks
  keep = change keep 5
  assert holds old n && holds keep.marks (n + 5)
  keep = keep
  assert holds keep.marks (n + 5)
  let second = keep.marks
  let other = note 700
  keep = other
  assert holds old n && holds second (n + 5) && holds keep.marks 700
  keep = if n % 2 == 0 then note 30 else other
  scribble ()
  assert holds old n && holds keep.marks (if n % 2 == 0 then 30 else 700)
  let r = ref keep
  let third = r.marks
  r = note 40
  keep = note 50
  assert holds third (if n % 2 == 0 then 30 else 700) && holds r.marks 50
}

fn globals n int = {
  saved = note n
  let old = saved.marks
  saved = note (n + 1)
  let second = saved.marks
  saved = Note { saved.name, (note (n + 2)).marks }
  scribble ()
  assert holds old n && holds second (n + 1) && holds saved.marks (n + 2)
}

fn some n int -> opt Note = if n < 0 then None else Some (note n)

fn options n int = {
  var keep = some n
  let old = (try keep).marks
  keep = some (n + 1)
  let second = (try keep).marks
  keep = note (n + 2)
  scribble ()
  assert holds old n && holds second (n + 1)
  if let x = keep then assert holds x.marks (n + 2) else panic "lost"
  let third = (try keep).marks
  keep = None
  scribble ()
  keep = Some (note (n + 3))
  assert holds third (n + 2)
  if let x = keep then assert holds x.marks (n + 3) else panic "lost"
}

fn nested n int = {
  var both = pair n
  both.notes[1] = note 80
  let old = both.notes[1].marks
  both = pair (n + 1)
  both.notes[1] = note 81
  scribble ()
  assert holds old 80 && holds both.notes[1].marks 81 && holds both.a (n + 1)
}

-- A received record, and one that owns a handle.
fn owned n int = {
  let tx, rx = channel Note 2
  try send tx (note n)
  try send tx (note (n + 1))
  var got = try recv rx
  let old = got.marks
  got = try recv rx
  let out, input = channel int 1
  var x = Own { got.marks, clone out }
  let first = x.marks
  let next = note (n + 2)
  x = Own { next.marks, clone out }
  scribble ()
  assert holds old n && holds got.marks (n + 1) && holds first (n + 1) && holds x.marks (n + 2)
  try send x.out n
  assert try recv input == n
}

fn main = {
  calls ()
  tasks ()
  constructed ()
  for i in 0..20 {
    forms i
    globals i
    options i
    owned i
    nested i
  }
  print "keep_slices: ok\n"
}
