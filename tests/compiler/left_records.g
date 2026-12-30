-- A record is left half built when a later field returns, breaks or
-- continues. The handles that it has taken are dropped once, wherever it
-- was built, and also those that wait for their turn. A handle whose
-- variable gets a new one in a later field goes into the record.
type Note = rec name str, marks slice int
type Port = rec out wchan int, inner Note
type Last = rec inner Note, out wchan int
type Two = rec one Port, last Last
type Ends = rec a wchan int, b wchan int
type Mixed = rec inner Note, ends Ends, one opt wchan int, two opt Ends, out wchan int

fn note n int -> Note = {
  var xs = arr 8 int
  xs[0] = n
  Note { "a name too long for a slice header", xs }
}

fn state r rchan int -> str = {
  select { recv r v => if let _ = v then "value" else "closed"; default => "open" }
}

fn first p Port -> int = p.inner.marks[0]

fn bound out wchan int, n int -> int = {
  let x = Port { out = out, inner = { if n > 0 then return 7; note 9 } }
  x.inner.marks[0]
}

fn waiting out wchan int, n int -> int = {
  let x = Last { inner = { if n > 0 then return 7; note 9 }, out = clone out }
  x.inner.marks[0]
}

fn replaced out wchan int, n int -> int = {
  let a, _ = channel int 1
  var x = Port { out = a, inner = note 1 }
  x = Port { out = out, inner = { if n > 0 then return 7; note 9 } }
  x.inner.marks[0]
}

fn through r ref Port, out wchan int, n int = {
  r = Port { out = out, inner = { if n > 0 then return; note 9 } }
}

fn referred out wchan int, n int -> int = {
  let a, _ = channel int 1
  var x = Port { out = a, inner = note 1 }
  through (ref x) out n
  if n > 0 then 7 else x.inner.marks[0]
}

fn pushed out wchan int, n int -> int = {
  var xs = buffer Port
  push xs Port { out = clone out, inner = note 1 }
  push xs Port { out = out, inner = { if n > 0 then return 7; note 9 } }
  xs[1].inner.marks[0]
}

fn passed out wchan int, n int -> int = first (Port { out = out, inner = { if n > 0 then return 7; note 9 } })

fn result out wchan int, n int -> Port = {
  let kept, _ = channel int 1
  Port { out = out, inner = { if n > 0 then return Port { out = kept, inner = note 7 }; note 9 } }
}

fn resulted out wchan int, n int -> int = first (result out n)

fn within out wchan int, n int -> int = {
  let x = Two { one = Port { clone out, note 2 }, last = Last { { if n > 0 then return 7; note 9 }, out } }
  x.last.inner.marks[0]
}

fn named out wchan int, n int -> int = {
  let ends = Ends { clone out, clone out }
  let more = Ends { clone out, clone out }
  let one = Some (clone out)
  let x = Mixed { inner = { if n > 0 then return 7; note 9 }, ends = ends, one = one, two = Some more, out = out }
  x.inner.marks[0]
}

fn renewed out wchan int, n int -> int = {
  let other, _ = channel int 1
  var o = out
  let x = Port { out = o, inner = { o = other; if n > 0 then return 7; note 9 } }
  x.inner.marks[0]
}

fn looped n int -> int = {
  var left = 0
  for i in 0..n {
    let out, _ = channel int 1
    let x = Port { out = out, inner = { if i % 2 == 1 then { left = left + 1; continue }; note i } }
    assert x.inner.marks[0] == i
  }
  left
}

fn later n int -> int = {
  yield ()
  n
}

type Job = rec inner Note, work task int

fn jobs n int -> int = {
  var left = 0
  for i in 0..n {
    let t = spawn coro later i
    let x = Job { inner = { if i % 2 == 1 then { left = left + 1; continue }; note i }, work = t }
    assert x.inner.marks[0] == i
    drop x
    yield ()
  }
  left
}

fn all out wchan int, n int, k int -> int = match k {
  0 => bound out n
  1 => waiting out n
  2 => replaced out n
  3 => referred out n
  4 => pushed out n
  5 => passed out n
  6 => resulted out n
  7 => within out n
  8 => named out n
  _ => renewed out n
}

fn main = {
  for k in 0..10 {
    for n in 0..2 {
      let out, input = channel int 1
      let v = all out n k
      assert v == 9 - 2 * n
      print (state input) " "
    }
  }
  print "loops " (looped 40000) " " (jobs 5000) "\n"
}
